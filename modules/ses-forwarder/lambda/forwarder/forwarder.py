"""Forward mail received by SES to external mailboxes such as Gmail.

SES receiving writes the raw message to S3 and then invokes this function. The
function drops anything SES judged spam, a virus or a DMARC failure, except
that a spam verdict is excused for a DMARC-authenticated sender on a configured
trusted domain. Spam rules log what they would hold and hold nothing. It maps each
receipt recipient to its destinations through a routing document read from SSM,
rewrites the headers so the forward is sent from a verified address on the
forwarding domain, and sends it with SES v2 raw content.

The header rewrite is a Python port of `processMessage` from
arithmetric/aws-lambda-ses-forwarder (MIT licensed, Copyright (c) 2015 Joe Turgeon):
only the header block is rewritten, and the body bytes are passed through
untouched, so multipart structure and attachments are never re-encoded.
"""

import dataclasses
import email.errors
import email.headerregistry
import email.message
import email.parser
import email.policy
import email.utils
import functools
import json
import logging
import os
import re
import time
import unicodedata
from collections.abc import Callable, Iterable, Mapping, Sequence
from typing import Literal, NotRequired, Protocol, Self, TypedDict, Unpack, runtime_checkable

logger: logging.Logger = logging.getLogger()
logger.setLevel(logging.INFO)

type VerdictName = Literal["spamVerdict", "virusVerdict", "dmarcVerdict"]
type ReceiptVerdictName = Literal["spamVerdict", "virusVerdict", "spfVerdict", "dkimVerdict", "dmarcVerdict"]
type Outcome = Literal["dropped", "store_only", "unrouted", "forwarded", "too_large"]
type SpamRule = Literal["brand_impersonation", "brand_impersonation_no_dmarc", "rotating_prefix_domain"]

CommonHeaders = TypedDict("CommonHeaders", {"from": list[str]}, total=False)

VERDICTS: tuple[VerdictName, ...] = ("spamVerdict", "virusVerdict", "dmarcVerdict")
DROPPED_HEADERS: frozenset[str] = frozenset({"from", "return-path", "sender", "message-id", "dkim-signature"})
SES_V2_MAX_MESSAGE_BYTES: int = 40 * 1024 * 1024
MAX_DESTINATIONS_PER_SEND: int = 50
ADDRESS_RE: re.Pattern[str] = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
ROTATING_LABEL_RE: re.Pattern[str] = re.compile(r"(?:try|use|meet)[a-z0-9-]{5,}|[a-z0-9-]{5,}works")


@dataclasses.dataclass(frozen=True)
class Brand:
    """A brand that phishing mail claims to be, and the domains it really sends from.

    Attributes:
        claim: Pattern found in a casefolded display name that claims the brand.
        domains: Lowercased domains the brand sends from; subdomains count too.
    """

    claim: re.Pattern[str]
    domains: tuple[str, ...]


BRANDS: tuple[Brand, ...] = (
    Brand(
        claim=re.compile(r"amazon|\baws\b"),
        domains=("amazon.com", "aws.com", "amazonaws.com", "amazonses.com", "registrar.amazon", "marketplace.aws"),
    ),
    Brand(claim=re.compile(r"github"), domains=("github.com",)),
    Brand(claim=re.compile(r"google"), domains=("google.com",)),
    Brand(claim=re.compile(r"microsoft"), domains=("microsoft.com",)),
)


class Verdict(TypedDict):
    """One SES receipt verdict."""

    status: str


class Receipt(TypedDict, total=False):
    """The `receipt` object of an SES event record, as far as the forwarder reads it."""

    recipients: list[str]
    spamVerdict: Verdict
    virusVerdict: Verdict
    spfVerdict: Verdict
    dkimVerdict: Verdict
    dmarcVerdict: Verdict
    action: dict[str, str]


class Mail(TypedDict):
    """The `mail` object of an SES event record, as far as the forwarder reads it."""

    messageId: str
    source: NotRequired[str]
    destination: NotRequired[list[str]]
    commonHeaders: NotRequired[CommonHeaders]


class SesRecord(TypedDict):
    """The `ses` object of one event record."""

    mail: Mail
    receipt: Receipt


class EventRecord(TypedDict):
    """One record of the event SES delivers to a receipt rule's Lambda action."""

    eventSource: NotRequired[str]
    eventVersion: NotRequired[str]
    ses: SesRecord


class SesEvent(TypedDict):
    """The event SES delivers to a receipt rule's Lambda action."""

    Records: list[EventRecord]


class ForwardResult(TypedDict):
    """What `forward` returns: the receipt rule disposition plus the outcome for tests and logs."""

    disposition: Literal["CONTINUE"]
    outcome: Outcome
    failed: NotRequired[list[str]]
    ses_message_ids: NotRequired[list[str]]


class StreamingBody(Protocol):
    """The readable body of an S3 object."""

    def read(self, amt: int | None = None, /) -> bytes:
        """Read up to `amt` bytes, or everything when `amt` is None.

        Args:
            amt: Most bytes to read.

        Returns:
            The bytes read, empty at the end of the stream.
        """
        ...


class GetObjectOutput(TypedDict):
    """The parts of an S3 GetObject response the forwarder reads."""

    Body: StreamingBody
    ContentLength: NotRequired[int]


@runtime_checkable
class S3Client(Protocol):
    """The S3 operations the forwarder uses."""

    def get_object(self, *, Bucket: str, Key: str) -> GetObjectOutput:
        """Read one object.

        Args:
            Bucket: Bucket name.
            Key: Object key.

        Returns:
            The object's body and length.
        """
        ...


class SsmParameter(TypedDict):
    """The parameter object of an SSM GetParameter response."""

    Value: str


class GetParameterOutput(TypedDict):
    """The parts of an SSM GetParameter response the forwarder reads."""

    Parameter: SsmParameter


@runtime_checkable
class SsmClient(Protocol):
    """The SSM operations the forwarder uses."""

    def get_parameter(self, *, Name: str) -> GetParameterOutput:
        """Read one parameter.

        Args:
            Name: Parameter name.

        Returns:
            The parameter and its value.
        """
        ...


class Destination(TypedDict):
    """The SES v2 SendEmail destination."""

    ToAddresses: list[str]


class RawMessage(TypedDict):
    """SES v2 raw message content."""

    Data: bytes


class RawContent(TypedDict):
    """SES v2 SendEmail content carrying a raw message."""

    Raw: RawMessage


class SendEmailRequest(TypedDict):
    """An SES v2 SendEmail request for raw content."""

    Destination: Destination
    Content: RawContent
    ConfigurationSetName: NotRequired[str]


class SendEmailOutput(TypedDict):
    """The parts of an SES v2 SendEmail response the forwarder reads."""

    MessageId: str


@runtime_checkable
class SesClient(Protocol):
    """The SES v2 operations the forwarder uses."""

    def send_email(self, **request: Unpack[SendEmailRequest]) -> SendEmailOutput:
        """Send one message.

        Args:
            **request: The SendEmail request.

        Returns:
            The SES message id.
        """
        ...


@dataclasses.dataclass(frozen=True)
class Clients:
    """The AWS clients one container reuses across invocations.

    Attributes:
        s3: S3 client.
        ses: SES v2 client.
        ssm: SSM client.
    """

    s3: S3Client
    ses: SesClient
    ssm: SsmClient


@dataclasses.dataclass(frozen=True)
class Config:
    """Runtime settings read from the function environment.

    Attributes:
        bucket: Bucket the SES receipt rule's S3 action writes raw messages to.
        prefix: Object key prefix the S3 action writes under; the key is prefix plus message id.
        routes_parameter: Name of the SSM parameter holding the routing document.
        from_address: Verified address on the forwarding domain every forward is sent from.
        from_label: Text appended to the original sender's name, as in `Jane via <label>`.
        configuration_set: SES configuration set to send through, or None.
        max_message_bytes: Largest rewritten message that is forwarded whole.
        routes_ttl_seconds: How long a container reuses the routing document it read.
        trusted_sender_domains: Lowercased From domains whose spam verdict is excused when DMARC passes.
        store_only_addresses: Lowercased addresses whose mail is kept in the bucket and never forwarded,
            whatever the routing document says; a plus-addressed variant counts as the address.
    """

    bucket: str
    prefix: str
    routes_parameter: str
    from_address: str
    from_label: str
    configuration_set: str | None = None
    max_message_bytes: int = SES_V2_MAX_MESSAGE_BYTES
    routes_ttl_seconds: int = 60
    trusted_sender_domains: tuple[str, ...] = ()
    store_only_addresses: tuple[str, ...] = ()

    @classmethod
    def from_env(cls, environ: Mapping[str, str] | None = None) -> Self:
        """Build the configuration from environment variables.

        Args:
            environ: Mapping to read from; defaults to `os.environ`.

        Returns:
            The populated `Config`.

        Raises:
            KeyError: A required variable is missing.
        """
        env = os.environ if environ is None else environ
        return cls(
            bucket=env["MAIL_BUCKET"],
            prefix=env.get("MAIL_PREFIX", ""),
            routes_parameter=env["ROUTES_PARAMETER"],
            from_address=env["FROM_ADDRESS"],
            from_label=env["FROM_LABEL"],
            configuration_set=env.get("CONFIGURATION_SET_NAME") or None,
            max_message_bytes=int(env.get("MAX_MESSAGE_BYTES", SES_V2_MAX_MESSAGE_BYTES)),
            routes_ttl_seconds=int(env.get("ROUTES_TTL_SECONDS", "60")),
            trusted_sender_domains=parse_domains(env.get("TRUSTED_SENDER_DOMAINS", "")),
            store_only_addresses=parse_addresses(env.get("STORE_ONLY_ADDRESSES", "")),
        )


@dataclasses.dataclass(frozen=True)
class Routing:
    """The routing document: per address or catch-all domain destinations, plus a default.

    Attributes:
        routes: Lowercased address (`tyler@example.com`) or domain (`@example.com`) to destinations.
        default: Destinations for a recipient no route matches; empty drops it.
    """

    routes: dict[str, tuple[str, ...]]
    default: tuple[str, ...]

    @classmethod
    def parse(cls, text: str) -> Self:
        """Parse and validate the JSON routing document.

        Args:
            text: JSON of the form `{"routes": {key: [address, ...]}, "default": [address, ...]}`.

        Returns:
            The validated `Routing`.

        Raises:
            ValueError: The document is not valid JSON or does not have the expected shape.
        """
        document: object = json.loads(text)
        if not isinstance(document, dict):
            raise ValueError("routing document must be a JSON object")
        raw_routes: object = document.get("routes", {})
        raw_default: object = document.get("default", [])
        if not isinstance(raw_routes, dict):
            raise ValueError("routes must be an object of address or @domain to a list of addresses")
        routes: dict[str, tuple[str, ...]] = {}
        for key, destinations in raw_routes.items():
            if not isinstance(key, str) or "@" not in key:
                raise ValueError(f"route key {key!r} must be an address or an @domain")
            routes[key.strip().lower()] = _validated_destinations(destinations, f"routes[{key!r}]")
        return cls(routes=routes, default=_validated_destinations(raw_default, "default"))

    def destinations_for(self, recipient: str) -> tuple[str, ...]:
        """Destinations for one recipient: the exact address, then its domain, then the default.

        Args:
            recipient: The address SES received the message for.

        Returns:
            A tuple of destination addresses, possibly empty.
        """
        address = recipient.strip().lower()
        if address in self.routes:
            return self.routes[address]
        domain = "@" + address.rpartition("@")[2]
        if domain in self.routes:
            return self.routes[domain]
        return self.default


def _validated_destinations(value: object, where: str) -> tuple[str, ...]:
    """Check that a destination list is a list of plausible addresses.

    Args:
        value: The decoded JSON value.
        where: Location used in the error message.

    Returns:
        The addresses as a tuple, in order.

    Raises:
        ValueError: The value is not a list of addresses.
    """
    if not isinstance(value, list):
        raise ValueError(f"{where} must be a list of email addresses")
    addresses = tuple(item for item in value if isinstance(item, str) and ADDRESS_RE.match(item))
    if len(addresses) != len(value):
        raise ValueError(f"{where} must be a list of email addresses")
    return addresses


class RoutingCache:
    """Per-container cache of the routing document, refreshed after a TTL."""

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        """Create an empty cache.

        Args:
            clock: Monotonic time source, replaceable in tests.
        """
        self._clock: Callable[[], float] = clock
        self._value: Routing | None = None
        self._name: str | None = None
        self._expires: float = 0.0

    def get(self, ssm: SsmClient, name: str, ttl_seconds: int) -> Routing:
        """Return the routing document, reading SSM when the cached copy is stale.

        Args:
            ssm: An SSM client.
            name: Parameter name.
            ttl_seconds: How long a read stays fresh.

        Returns:
            The parsed `Routing`.

        Raises:
            ValueError: The parameter value is not a valid routing document.
        """
        now = self._clock()
        if self._value is not None and self._name == name and now < self._expires:
            return self._value
        response = ssm.get_parameter(Name=name)
        value = Routing.parse(response["Parameter"]["Value"])
        self._value = value
        self._name = name
        self._expires = now + ttl_seconds
        return value


def parse_domains(text: str) -> tuple[str, ...]:
    """Split a comma separated domain list into lowercased domains.

    Args:
        text: Domains separated by commas; blanks and surrounding whitespace are ignored.

    Returns:
        The domains, lowercased, in order.
    """
    return tuple(domain for part in text.split(",") if (domain := part.strip().lower().rstrip(".")))


def base_address(address: str) -> str:
    """An address lowercased with any plus tag removed from its local part.

    Args:
        address: An email address such as `Team+tag@Example.com`.

    Returns:
        The address without its plus tag, lowercased, such as `team@example.com`.
    """
    local, at, domain = address.strip().lower().rpartition("@")
    if not at:
        return domain
    return f"{local.partition('+')[0]}@{domain}"


def parse_addresses(text: str) -> tuple[str, ...]:
    """Split a comma separated address list into base addresses.

    Args:
        text: Addresses separated by commas; blanks and surrounding whitespace are ignored.

    Returns:
        Each address lowercased without a plus tag, in order.
    """
    return tuple(base_address(part) for part in text.split(",") if part.strip())


def split_store_only(recipients: Iterable[str], store_only: Iterable[str]) -> tuple[list[str], list[str]]:
    """Separate the recipients that are store-only test inboxes from the ones that are routed.

    Args:
        recipients: Addresses from the receipt.
        store_only: Lowercased addresses never forwarded.

    Returns:
        The routed recipients and the store-only recipients, each in receipt order.
    """
    kept = set(store_only)
    routed: list[str] = []
    stored: list[str] = []
    for recipient in recipients:
        (stored if base_address(recipient) in kept else routed).append(recipient)
    return routed, stored


def verdict_status(receipt: Receipt, name: ReceiptVerdictName) -> str:
    """The uppercased status of one receipt verdict.

    Args:
        receipt: The `receipt` object of the SES event record.
        name: The verdict to read.

    Returns:
        The status, such as `PASS` or `FAIL`, or an empty string when SES sent none.
    """
    verdict = receipt.get(name)
    return "" if verdict is None else verdict.get("status", "").upper()


def sender_domain(mail: Mail) -> str | None:
    """The domain of the message's single From address, as SES parsed it.

    Args:
        mail: The `mail` object of the SES event record.

    Returns:
        The lowercased domain, or None when the From header is missing, lists several
        addresses, or carries no domain.
    """
    senders = mail.get("commonHeaders", {}).get("from", [])
    if len(senders) != 1:
        return None
    addresses = email.utils.getaddresses(senders)
    if len(addresses) != 1:
        return None
    local, at, domain = addresses[0][1].rpartition("@")
    domain = domain.strip().lower().rstrip(".")
    if not local or not at or not domain:
        return None
    return domain


def domain_is_trusted(domain: str, trusted: Iterable[str]) -> bool:
    """Whether a domain is a trusted domain or a subdomain of one.

    Args:
        domain: The lowercased sender domain.
        trusted: Lowercased trusted domains.

    Returns:
        True when the domain equals a trusted domain or ends in `.<trusted>`.
    """
    return any(domain == entry or domain.endswith(f".{entry}") for entry in trusted)


def spam_verdict_excused(receipt: Receipt, mail: Mail, trusted: Sequence[str]) -> str | None:
    """Decide whether a spam FAIL may be overridden for an authenticated trusted sender.

    DMARC passes only when SPF or DKIM passes for a domain aligned with the From
    domain, so a DMARC PASS proves the From domain sent the message. A spam verdict
    is excused only for such a sender whose From domain is on the trusted list.

    Args:
        receipt: The `receipt` object of the SES event record.
        mail: The `mail` object of the SES event record.
        trusted: Lowercased trusted sender domains; empty excuses nothing.

    Returns:
        The trusted sender domain when the spam verdict is excused, otherwise None.
    """
    if not trusted or verdict_status(receipt, "dmarcVerdict") != "PASS":
        return None
    domain = sender_domain(mail)
    if domain is None or not domain_is_trusted(domain, trusted):
        return None
    return domain


def failed_verdicts(receipt: Receipt) -> list[str]:
    """Names of the spam, virus and DMARC verdicts whose status is FAIL.

    Args:
        receipt: The `receipt` object of the SES event record.

    Returns:
        A list of verdict names, empty when the message may be forwarded.
    """
    failed: list[str] = []
    for name in VERDICTS:
        verdict = receipt.get(name)
        if verdict is not None and verdict.get("status", "").upper() == "FAIL":
            failed.append(name)
    return failed


def resolve_destinations(recipients: Iterable[str], routing: Routing, excluded: Iterable[str]) -> list[str]:
    """Union of the destinations of every recipient, de-duplicated in order.

    Args:
        recipients: Addresses from the receipt.
        routing: The `Routing` in force.
        excluded: Addresses never forwarded to, compared case-insensitively, which stops loops.

    Returns:
        A list of destination addresses.
    """
    blocked = {address.lower() for address in excluded}
    seen: set[str] = set()
    result: list[str] = []
    for recipient in recipients:
        for destination in routing.destinations_for(recipient):
            key = destination.lower()
            if key in blocked or key in seen:
                continue
            seen.add(key)
            result.append(destination)
    return result


def split_message(raw: bytes) -> tuple[bytes, bytes]:
    """Split a raw message into its header block and the remainder.

    Args:
        raw: The message bytes.

    Returns:
        A tuple of the header block, ending in its last line ending, and the rest, which starts
        with the blank line separating headers from body; the rest is empty for a header-only message.
    """
    candidates = [(raw.find(sep), sep) for sep in (b"\r\n\r\n", b"\n\n") if raw.find(sep) != -1]
    if not candidates:
        return raw, b""
    position, separator = min(candidates)
    cut = position + len(separator) // 2
    return raw[:cut], raw[cut:]


def header_fields(header_block: bytes) -> list[bytes]:
    """Split a header block into fields, keeping folded continuation lines with their field.

    Args:
        header_block: The header bytes from `split_message`.

    Returns:
        A list of raw field byte strings, each with its own line endings.
    """
    fields: list[bytes] = []
    for line in header_block.splitlines(keepends=True):
        if fields and line[:1] in (b" ", b"\t"):
            fields[-1] += line
        else:
            fields.append(line)
    return fields


def field_name(field: bytes) -> str:
    """Lowercased name of a raw header field.

    Args:
        field: One raw field from `header_fields`.

    Returns:
        The name before the colon, lowercased, or an empty string when there is no colon.
    """
    name, colon, _ = field.partition(b":")
    return name.strip().decode("ascii", "replace").lower() if colon else ""


def field_value(field: bytes) -> bytes:
    """Raw value of a header field, with its trailing line ending removed.

    Args:
        field: One raw field from `header_fields`.

    Returns:
        The bytes after the colon, folding kept, leading space stripped.
    """
    return field.partition(b":")[2].lstrip(b" \t").rstrip(b"\r\n")


def parse_headers(header_block: bytes) -> email.message.EmailMessage:
    """Parse a header block, reading raw non-ASCII bytes as UTF-8.

    Args:
        header_block: The header bytes from `split_message`.

    Returns:
        A message holding only the headers; bytes that are not UTF-8 become replacement characters.
    """
    text = header_block.decode("utf-8", "replace")
    return email.parser.Parser(policy=email.policy.default).parsestr(text, headersonly=True)


def encodable(text: str) -> str:
    """Text with each lone surrogate, left by a wrongly encoded word, replaced by U+FFFD.

    Args:
        text: Text decoded from a header.

    Returns:
        Text that always encodes as UTF-8.
    """
    return re.sub("[\ud800-\udfff]", "\ufffd", text)


def from_addresses(header_block: bytes) -> list[tuple[str, str]]:
    """Display name and address of each mailbox in the message's From, decoded.

    Args:
        header_block: The header bytes from `split_message`.

    Returns:
        A list of display name and address pairs, empty when From could not be read.
    """
    addresses: tuple[email.headerregistry.Address, ...] = ()
    try:
        header: object = parse_headers(header_block)["From"]
        if isinstance(header, email.headerregistry.AddressHeader):
            addresses = header.addresses
    except (IndexError, ValueError):
        addresses = ()
    return [(encodable(each.display_name or ""), encodable(each.addr_spec or "")) for each in addresses]


def original_sender(header_block: bytes) -> tuple[str, str]:
    """Display name and address of the message's From, decoded.

    Args:
        header_block: The header bytes from `split_message`.

    Returns:
        A tuple of display name and address; either is empty when it could not be read.
    """
    return next(iter(from_addresses(header_block)), ("", ""))


def impersonates_brand(display_name: str, domain: str) -> bool:
    """Whether a display name claims a brand that does not send from the domain.

    Args:
        display_name: The decoded display name of the From header.
        domain: The lowercased From domain.

    Returns:
        True when any claimed brand does not own the domain or a parent of it.
    """
    name = unicodedata.normalize("NFKC", display_name).casefold()
    return any(brand.claim.search(name) and not domain_is_trusted(domain, brand.domains) for brand in BRANDS)


def has_rotating_label(domain: str) -> bool:
    """Whether a domain is named like the throwaway domains cold mail campaigns rotate through.

    Args:
        domain: The lowercased From domain.

    Returns:
        True when a label before the last starts with try, use or meet, or ends in works.
    """
    return any(ROTATING_LABEL_RE.fullmatch(label) for label in domain.split(".")[:-1])


def matching_spam_rules(display_name: str, domain: str, receipt: Receipt) -> list[SpamRule]:
    """The spam rules a message matches.

    SES reports a DMARC verdict of GRAY when the From domain has no usable DMARC record.

    Args:
        display_name: The decoded display name of the From header.
        domain: The lowercased From domain.
        receipt: The `receipt` object of the SES event record.

    Returns:
        The matching rule names, empty when no rule would hold the message.
    """
    rules: list[SpamRule] = []
    if impersonates_brand(display_name, domain):
        rules.append("brand_impersonation")
        if verdict_status(receipt, "dmarcVerdict") == "GRAY":
            rules.append("brand_impersonation_no_dmarc")
    if has_rotating_label(domain):
        rules.append("rotating_prefix_domain")
    return rules


def report_spam_rules(header_block: bytes, receipt: Receipt) -> None:
    """Log each spam rule that would hold a message, without holding it.

    The log line carries only the rule and the From domain, never an address or a name. This runs
    before the send and never raises, so a failure here neither stops a forward nor makes Lambda
    retry one that was already sent; it is logged by its exception type alone.

    Args:
        header_block: The header bytes from `split_message`.
        receipt: The `receipt` object of the SES event record.
    """
    try:
        name, address = original_sender(header_block)
        domain = address.rpartition("@")[2].strip().lower().rstrip(".")
        if not domain:
            return
        for rule in matching_spam_rules(name, domain, receipt):
            log("spam_rule_would_hold", rule=rule, sender_domain=domain)
    except Exception as error:  # noqa: BLE001
        log("spam_rules_failed", error=type(error).__name__)


def format_from(display_name: str, address: str) -> str:
    """Format a From header value, quoting the name and RFC 2047 encoding it when it is not ASCII.

    Args:
        display_name: The decoded display name.
        address: The address.

    Returns:
        The header value as a string.
    """
    if display_name.isascii():
        escaped = display_name.replace("\\", "\\\\").replace('"', '\\"')
        return f'"{escaped}" <{address}>'
    return email.utils.formataddr((display_name, address), charset="utf-8")


def forwarded_display_name(name: str, address: str, label: str) -> str:
    """The display name a forward is sent under: the original sender's, then `via <label>`.

    Args:
        name: The original display name, possibly empty.
        address: The original address, used when there is no display name.
        label: The forwarding label.

    Returns:
        The new display name.
    """
    who = " ".join((name or address or "Unknown sender").split())
    return f"{who} via {label}"


def ascii_address(address: str) -> str | None:
    """An address in the ASCII form SES accepts, with an internationalized domain in IDNA form.

    Args:
        address: The decoded address.

    Returns:
        The ASCII address, or None when the local part is not ASCII or the domain has no IDNA form
        that decodes back to it.
    """
    if address.isascii():
        return address
    local, _, domain = address.rpartition("@")
    if not local.isascii():
        return None
    try:
        encoded = domain.encode("idna")
        if encoded.decode("idna") != unicodedata.normalize("NFC", domain).lower():
            return None
    except UnicodeError:
        return None
    return f"{local}@{encoded.decode('ascii')}"


def reply_to_value(original: bytes) -> bytes | None:
    """The Reply-To value that sends replies to the mailboxes in an address header.

    An ASCII value is kept byte for byte. One that cannot be written in ASCII is left out, and
    `reply_to_dropped` is logged with only the reason.

    Args:
        original: Raw value of the received From or Reply-To.

    Returns:
        An ASCII header value, or None when there is no Reply-To to send.
    """
    if original.isascii():
        return original or None
    mailboxes = [(name, address) for name, address in from_addresses(b"From: " + original + b"\n") if "@" in address]
    if not mailboxes:
        log("reply_to_dropped", reason="no_readable_address")
        return None
    values: list[str] = []
    for name, address in mailboxes:
        encoded = ascii_address(address)
        if encoded is None:
            log("reply_to_dropped", reason="address_not_ascii_encodable")
            return None
        display_name = " ".join(name.split())
        values.append(format_from(display_name, encoded) if display_name else encoded)
    return ", ".join(values).encode("ascii")


def ascii_field(field: bytes, newline: bytes) -> bytes:
    """A raw header field with non-ASCII text encoded, or the same bytes when it is already ASCII.

    Args:
        field: One raw field from `header_fields`.
        newline: The message's line ending.

    Returns:
        One ASCII header field. Text that cannot be encoded has question marks in its place.
    """
    if field.isascii():
        return field
    try:
        policy = email.policy.default.clone(linesep=newline.decode("ascii"))
        folded = "".join(policy.fold(name, value) for name, value in parse_headers(field).items()).encode("ascii")
        if len(header_fields(folded)) == 1:
            return folded
    except (email.errors.MessageError, IndexError, ValueError):
        pass
    return field.decode("utf-8", "replace").encode("ascii", "replace")


def rewrite(raw: bytes, from_address: str, from_label: str) -> bytes:
    """Rewrite a received message's headers so the forward passes SPF and DMARC.

    From becomes `"<original name> via <label>" <from_address>`; the original From becomes
    Reply-To unless the message already has one; Return-Path, Sender, Message-ID and every
    DKIM-Signature are removed. Headers holding raw non-ASCII bytes are encoded, and a Reply-To that
    cannot be is left out. The body is passed through byte for byte.

    Args:
        raw: The received message bytes.
        from_address: Verified forwarding address.
        from_label: Label appended to the sender's name.

    Returns:
        The rewritten message bytes.
    """
    header_block, rest = split_message(raw)
    newline = b"\r\n" if b"\r\n" in header_block else b"\n"
    fields = header_fields(header_block)
    names = [field_name(field) for field in fields]

    original_from = next((field_value(f) for f, n in zip(fields, names) if n == "from"), b"")
    original_reply_to = next((field_value(f) for f, n in zip(fields, names) if n == "reply-to"), None)
    name, address = original_sender(header_block)

    kept = [
        ascii_field(field, newline)
        for field, n in zip(fields, names)
        if n not in DROPPED_HEADERS and (n != "reply-to" or field.isascii())
    ]
    if kept and not kept[-1].endswith(b"\n"):
        kept[-1] += newline
    new_from = format_from(forwarded_display_name(name, address, from_label), from_address)
    kept.append(b"From: " + new_from.encode("utf-8") + newline)
    if original_reply_to is None or not original_reply_to.isascii():
        reply_to = reply_to_value(original_from if original_reply_to is None else original_reply_to)
        if reply_to:
            kept.append(b"Reply-To: " + reply_to + newline)

    if not rest:
        rest = newline
    return b"".join(kept) + rest


def too_large_notice(
    raw_header_block: bytes,
    size: int,
    limit: int,
    location: str,
    from_address: str,
    from_label: str,
    recipients: Sequence[str],
) -> bytes:
    """A short message sent in place of a forward that exceeds the size limit.

    Args:
        raw_header_block: Header bytes of the original message, used for its From, Subject and Date.
        size: Size of the message in bytes.
        limit: The limit it exceeded.
        location: `s3://bucket/key` of the stored original.
        from_address: Verified forwarding address.
        from_label: Label appended to the sender's name.
        recipients: Addresses the original was received for.

    Returns:
        The notice as raw message bytes.
    """
    original = parse_headers(raw_header_block)
    subject = str(original.get("Subject", "") or "(no subject)")
    sender_raw = str(original.get("From", "") or "")
    name, address = original_sender(raw_header_block)

    notice = email.message.EmailMessage()
    notice["From"] = format_from(forwarded_display_name(name, address, from_label), from_address)
    raw_from = next((field_value(f) for f in header_fields(raw_header_block) if field_name(f) == "from"), b"")
    reply_to = reply_to_value(raw_from)
    if reply_to:
        notice["Reply-To"] = sender_raw if raw_from.isascii() else reply_to.decode("ascii")
    notice["To"] = ", ".join(recipients)
    notice["Subject"] = f"[Too large to forward] {subject}"
    notice["Date"] = email.utils.formatdate(localtime=False)
    notice.set_content(
        "A message was received but is too large to forward.\n\n"
        f"From: {sender_raw or '(unknown)'}\n"
        f"To: {', '.join(recipients)}\n"
        f"Subject: {subject}\n"
        f"Date: {original.get('Date', '(unknown)')}\n"
        f"Size: {size} bytes (limit {limit})\n\n"
        f"The original is stored at {location}.\n"
    )
    return notice.as_bytes(policy=email.policy.SMTP)


def send(ses: SesClient, raw: bytes, destinations: Sequence[str], configuration_set: str | None) -> list[str]:
    """Send raw message bytes to the destinations, at most 50 per call.

    Args:
        ses: An SES v2 client.
        raw: The message bytes.
        destinations: Destination addresses.
        configuration_set: Configuration set name, or None.

    Returns:
        The SES message ids, one per call.
    """
    message_ids: list[str] = []
    for start in range(0, len(destinations), MAX_DESTINATIONS_PER_SEND):
        request: SendEmailRequest = {
            "Destination": {"ToAddresses": list(destinations[start : start + MAX_DESTINATIONS_PER_SEND])},
            "Content": {"Raw": {"Data": raw}},
        }
        if configuration_set:
            request["ConfigurationSetName"] = configuration_set
        message_ids.append(ses.send_email(**request)["MessageId"])
    return message_ids


def log(event: str, **fields: object) -> None:
    """Write one JSON log line.

    Args:
        event: Short event name, for metric filters.
        **fields: Additional fields.
    """
    logger.info(json.dumps({"event": event, **fields}, default=str))


def forward(event: SesEvent, config: Config, s3: S3Client, ses: SesClient, ssm: SsmClient, cache: RoutingCache) -> ForwardResult:
    """Process one SES receipt event.

    Args:
        event: The Lambda event SES delivered.
        config: The `Config` in force.
        s3: An S3 client.
        ses: An SES v2 client.
        ssm: An SSM client.
        cache: The `RoutingCache` for this container.

    Returns:
        A dict with a `disposition` of `CONTINUE`, plus the `outcome` for tests and logs.
    """
    record = event["Records"][0]["ses"]
    mail = record["mail"]
    receipt = record["receipt"]
    message_id = mail["messageId"]
    recipients: list[str] = list(receipt.get("recipients") or mail.get("destination") or [])
    source = mail.get("source", "")

    failed = failed_verdicts(receipt)
    if failed == ["spamVerdict"] and (domain := spam_verdict_excused(receipt, mail, config.trusted_sender_domains)):
        log("forward_spam_excused", message_id=message_id, source=source, recipients=recipients, sender_domain=domain)
        failed = []
    if failed:
        log("forward_dropped", message_id=message_id, source=source, recipients=recipients, failed=failed)
        return {"disposition": "CONTINUE", "outcome": "dropped", "failed": failed}

    routed, _ = split_store_only(recipients, config.store_only_addresses)
    if not routed:
        log("forward_store_only", message_id=message_id, recipients=recipients)
        return {"disposition": "CONTINUE", "outcome": "store_only"}

    routing = cache.get(ssm, config.routes_parameter, config.routes_ttl_seconds)
    destinations = resolve_destinations(routed, routing, excluded=[config.from_address, *recipients])
    if not destinations:
        log("forward_unrouted", message_id=message_id, source=source, recipients=recipients)
        return {"disposition": "CONTINUE", "outcome": "unrouted"}

    key = f"{config.prefix}{message_id}"
    location = f"s3://{config.bucket}/{key}"
    obj = s3.get_object(Bucket=config.bucket, Key=key)
    size = int(obj.get("ContentLength") or 0)

    if size > config.max_message_bytes:
        header_block = _read_header_block(obj["Body"])
        report_spam_rules(header_block, receipt)
    else:
        raw = obj["Body"].read()
        header_block = split_message(raw)[0]
        report_spam_rules(header_block, receipt)
        message = rewrite(raw, config.from_address, config.from_label)
        size = len(message)
        if size <= config.max_message_bytes:
            ids = send(ses, message, destinations, config.configuration_set)
            log("forward_sent", message_id=message_id, recipients=recipients, destinations=len(destinations), size=size, ses_message_ids=ids)
            return {"disposition": "CONTINUE", "outcome": "forwarded", "ses_message_ids": ids}

    notice = too_large_notice(header_block, size, config.max_message_bytes, location, config.from_address, config.from_label, recipients)
    ids = send(ses, notice, destinations, config.configuration_set)
    log("forward_too_large", message_id=message_id, recipients=recipients, size=size, limit=config.max_message_bytes, location=location, ses_message_ids=ids)
    return {"disposition": "CONTINUE", "outcome": "too_large", "ses_message_ids": ids}


def _read_header_block(body: StreamingBody, limit: int = 1024 * 1024) -> bytes:
    """Read only as much of a streamed body as holds its header block.

    Args:
        body: A streaming body with `read(amount)`.
        limit: Most bytes to read looking for the end of the headers.

    Returns:
        The header block bytes.
    """
    buffer = b""
    while len(buffer) < limit:
        chunk = body.read(64 * 1024)
        if not chunk:
            break
        buffer += chunk
        if b"\r\n\r\n" in buffer or b"\n\n" in buffer:
            break
    return split_message(buffer)[0]


_cache: RoutingCache = RoutingCache()


def _require[T](client: object, kind: type[T]) -> T:
    """Check that a client offers the operations the forwarder calls.

    Args:
        client: The client to check.
        kind: The protocol it must satisfy.

    Returns:
        The client, narrowed to the protocol.

    Raises:
        TypeError: The client lacks one of the operations.
    """
    if not isinstance(client, kind):
        raise TypeError(f"{type(client).__name__} does not provide {kind.__name__}")
    return client


@functools.cache
def _clients() -> Clients:
    """The boto3 clients, created once per container and reused across invocations.

    Returns:
        The S3, SES v2 and SSM clients.
    """
    import boto3

    return Clients(
        s3=_require(boto3.client("s3"), S3Client),
        ses=_require(boto3.client("sesv2"), SesClient),
        ssm=_require(boto3.client("ssm"), SsmClient),
    )


def handler(event: SesEvent, context: object) -> ForwardResult:
    """Lambda entry point for the SES receipt rule's Lambda action.

    Args:
        event: The SES event.
        context: The Lambda context, unused.

    Returns:
        The result of `forward`.
    """
    clients = _clients()
    return forward(event, Config.from_env(), clients.s3, clients.ses, clients.ssm, _cache)
