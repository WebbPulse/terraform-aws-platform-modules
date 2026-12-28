"""Behaviour of the SES forwarder over fixture messages and fake AWS clients."""

import email.message
import email.parser
import email.policy
import json
from typing import Unpack

import pytest

import forwarder
from conftest import FROM_ADDRESS, ROUTES, FakeSsm, Harness, load, make_event


def parse(raw: bytes) -> email.message.EmailMessage:
    """Parse message bytes with the modern policy.

    Args:
        raw: Message bytes.

    Returns:
        The parsed message.
    """
    return email.parser.BytesParser(policy=email.policy.default).parsebytes(raw)


def sent_message(harness: Harness, index: int = 0) -> bytes:
    """The raw bytes of one SES request the harness recorded.

    Args:
        harness: The harness.
        index: Which request.

    Returns:
        The message bytes.
    """
    return harness.ses.requests[index]["Content"]["Raw"]["Data"]


@pytest.mark.parametrize("verdict", ["spam", "virus", "dmarc"])
def test_a_failed_verdict_drops_the_message(harness: Harness, verdict: str, caplog: pytest.LogCaptureFixture) -> None:
    """A FAIL on spam, virus or DMARC is logged and nothing is read or sent."""
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(**{verdict: "FAIL"}))

    assert result["outcome"] == "dropped"
    assert result.get("failed") == [f"{verdict}Verdict"]
    assert harness.ses.requests == []
    assert harness.s3.calls == []
    assert "forward_dropped" in caplog.text


@pytest.mark.parametrize("status", ["GRAY", "PROCESSING_FAILED", "DISABLED", "PASS"])
def test_only_fail_drops(harness: Harness, status: str) -> None:
    """Verdicts other than FAIL, including GRAY and DISABLED, still forward."""
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(spam=status, virus=status, dmarc=status))
    assert result["outcome"] == "forwarded"


def test_the_message_is_read_from_the_bucket_and_prefix(harness: Harness) -> None:
    """The object key is the configured prefix plus the SES message id."""
    harness.store("abc-123", load("plain.eml"))
    harness.run(make_event(message_id="abc-123"))
    assert harness.s3.calls == [("mail-inbound", "inbound/abc-123")]


@pytest.mark.parametrize("crlf", [True, False])
def test_from_is_rewritten_with_the_display_name_and_label(harness: Harness, crlf: bool) -> None:
    """From carries the original name plus `via <label>` on the verified address."""
    harness.store("msg-1", load("plain.eml", crlf=crlf))
    harness.run(make_event())
    raw = sent_message(harness)

    assert b'\nFrom: "Jane Doe via webbpulse" <forwarder@webbpulse.com>' in raw
    message = parse(raw)
    assert message["From"].addresses[0].addr_spec == FROM_ADDRESS
    assert message["From"].addresses[0].display_name == "Jane Doe via webbpulse"


def test_reply_to_becomes_the_original_sender(harness: Harness) -> None:
    """With no Reply-To, replying reaches the original sender."""
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    message = parse(sent_message(harness))
    assert message["Reply-To"].addresses[0].addr_spec == "jane@example.org"
    assert message["Reply-To"].addresses[0].display_name == "Jane Doe"
    assert len(message.get_all("Reply-To") or []) == 1


def test_an_existing_reply_to_is_kept(harness: Harness) -> None:
    """A message that already names a Reply-To keeps it and gains no second one."""
    harness.store("msg-1", load("reply_to.eml"))
    harness.run(make_event(recipients=("billing@webbpulse.com",)))
    message = parse(sent_message(harness))
    assert message.get_all("Reply-To") == ["tickets@vendor.example"]
    assert message["From"].addresses[0].display_name == "Support Team via webbpulse"


def test_identity_headers_are_stripped(harness: Harness) -> None:
    """Return-Path, Sender, Message-ID and every DKIM-Signature, folded lines included, are removed."""
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    raw = sent_message(harness)
    header_block, _ = forwarder.split_message(raw)
    names = [forwarder.field_name(field) for field in forwarder.header_fields(header_block)]

    for dropped in ("return-path", "sender", "message-id", "dkim-signature"):
        assert dropped not in names
    assert names.count("from") == 1
    assert b"CCCC" not in header_block
    assert "received" in names
    assert "subject" in names


def test_the_body_is_passed_through_byte_for_byte(harness: Harness) -> None:
    """Header-looking lines in the body are untouched, and the body bytes are identical."""
    original = load("plain.eml")
    harness.store("msg-1", original)
    harness.run(make_event())
    raw = sent_message(harness)
    assert forwarder.split_message(raw)[1] == forwarder.split_message(original)[1]
    assert b"From: this line is in the body and must not be touched" in raw
    assert b"Message-ID: neither is this one" in raw


def test_multipart_with_an_attachment_survives_intact(harness: Harness) -> None:
    """The MIME tree, both alternatives and the attachment bytes are unchanged."""
    original = load("multipart_attachment.eml")
    harness.store("msg-1", original)
    harness.run(make_event())
    before, after = parse(original), parse(sent_message(harness))

    assert after.get_content_type() == "multipart/mixed"
    assert [part.get_content_type() for part in after.walk()] == [part.get_content_type() for part in before.walk()]
    attachment = next(after.iter_attachments())
    assert attachment.get_filename() == "report.pdf"
    assert attachment.get_content() == next(before.iter_attachments()).get_content()
    assert attachment.get_content().startswith(b"%PDF-1.4")
    assert after["From"].addresses[0].display_name == 'Alice "Al" Smith via webbpulse'
    assert after["Reply-To"].addresses[0].addr_spec == "alice@example.com"


def test_a_non_ascii_display_name_is_encoded(harness: Harness) -> None:
    """An RFC 2047 encoded name is decoded, suffixed, and encoded again."""
    harness.store("msg-1", load("non_ascii.eml", crlf=False))
    harness.run(make_event(recipients=("random@webbpulse.com",)))
    raw = sent_message(harness)
    header_block, _ = forwarder.split_message(raw)
    assert header_block.isascii()
    message = parse(raw)
    assert message["From"].addresses[0].display_name == "José García via webbpulse"
    assert message["From"].addresses[0].addr_spec == FROM_ADDRESS


@pytest.mark.parametrize("limit", [forwarder.SES_V2_MAX_MESSAGE_BYTES, 10])
@pytest.mark.parametrize(
    ("sender", "name"),
    [
        ("Jörg Müller".encode(), "Jörg Müller"),
        ('"Müller, Jörg"'.encode(), "Müller, Jörg"),
        ("山田太郎".encode(), "山田太郎"),
        (b"J\xf6rg", "J\ufffdrg"),
    ],
)
def test_a_raw_non_ascii_from_name_is_forwarded_encoded(sender: bytes, name: str, limit: int) -> None:
    """Raw UTF-8 survives, undecodable bytes are replaced, and the identity headers sent are ASCII."""
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", b"From: " + sender + b" <joerg@example.com>\r\nSubject: Hello\r\n\r\nBody\r\n")
    harness.run(make_event())

    raw = sent_message(harness)
    assert forwarder.split_message(raw)[0].isascii()
    message = parse(raw)
    assert message["From"].addresses[0].display_name == f"{name} via webbpulse"
    assert message["From"].addresses[0].addr_spec == FROM_ADDRESS
    assert message["Reply-To"].addresses[0].display_name == name
    assert message["Reply-To"].addresses[0].addr_spec == "joerg@example.com"


@pytest.mark.parametrize("limit", [forwarder.SES_V2_MAX_MESSAGE_BYTES, 10])
def test_a_wrongly_encoded_word_in_the_from_name_is_still_forwarded(limit: int) -> None:
    """An encoded word whose bytes do not match its charset is forwarded with a replacement character."""
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", message_from("=?utf-8?q?J=F6rg?= <joerg@example.com>"))
    harness.run(make_event())

    message = parse(sent_message(harness))
    assert message["From"].addresses[0].display_name == "J\ufffdrg via webbpulse"
    assert message["Reply-To"].addresses[0].addr_spec == "joerg@example.com"


def reply_to_drops(caplog: pytest.LogCaptureFixture) -> list[object]:
    """The `reply_to_dropped` lines logged so far.

    Args:
        caplog: The log capture.

    Returns:
        The parsed lines.
    """
    lines = [json.loads(record.getMessage()) for record in caplog.records if record.name == forwarder.logger.name]
    return [line for line in lines if line["event"] == "reply_to_dropped"]


@pytest.mark.parametrize("limit", [forwarder.SES_V2_MAX_MESSAGE_BYTES, 10])
@pytest.mark.parametrize(
    ("sender", "reason"),
    [
        ("Jörg <jörg@example.com>", "address_not_ascii_encodable"),
        ("Jörg <info@straße.example>", "address_not_ascii_encodable"),
        ("Jörg <info@" + "ö" * 80 + ".example>", "address_not_ascii_encodable"),
        ("Jörg", "no_readable_address"),
        ("Jörg <jörg>", "no_readable_address"),
    ],
)
def test_a_sender_that_cannot_be_written_in_ascii_gets_no_reply_to(
    sender: str, reason: str, limit: int, caplog: pytest.LogCaptureFixture
) -> None:
    """The message is forwarded without a Reply-To, and the log gives only the reason."""
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", message_from(sender))
    harness.run(make_event())

    raw = sent_message(harness)
    assert forwarder.split_message(raw)[0].isascii()
    message = parse(raw)
    assert message["From"].addresses[0].addr_spec == FROM_ADDRESS
    assert message["Reply-To"] is None
    assert reply_to_drops(caplog) == [{"event": "reply_to_dropped", "reason": reason}]


@pytest.mark.parametrize("limit", [forwarder.SES_V2_MAX_MESSAGE_BYTES, 10])
def test_an_internationalized_sender_domain_is_replied_to_in_its_idna_form(
    limit: int, caplog: pytest.LogCaptureFixture
) -> None:
    """A domain with an IDNA form keeps its Reply-To."""
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", message_from("Jörg <info@müller.example>"))
    harness.run(make_event())

    message = parse(sent_message(harness))
    assert message["Reply-To"].addresses[0].addr_spec == "info@xn--mller-kva.example"
    assert reply_to_drops(caplog) == []


@pytest.mark.parametrize(
    ("reply_to", "expected"),
    [("Büro <office@example.com>", ["office@example.com"]), ("büro@example.com", [])],
)
def test_an_existing_raw_non_ascii_reply_to_is_encoded_or_dropped(
    harness: Harness, reply_to: str, expected: list[str]
) -> None:
    """A Reply-To the sender set is never replaced by their From."""
    harness.store("msg-1", f"Reply-To: {reply_to}\r\n".encode() + message_from("Jane <jane@example.org>"))
    harness.run(make_event())

    raw = sent_message(harness)
    assert forwarder.split_message(raw)[0].isascii()
    assert [each.addr_spec for each in getattr(parse(raw)["Reply-To"], "addresses", ())] == expected


@pytest.mark.parametrize("newline", ["\r\n", "\n"])
def test_other_raw_non_ascii_headers_are_encoded(harness: Harness, newline: str) -> None:
    """Raw UTF-8 in any header is encoded; ASCII headers and the body keep their bytes."""
    lines = [
        "From: Jane <jane@example.org>",
        "To: Büro <office@example.com>",
        "Subject: Grüße aus Köln",
        "X-Folded: one",
        "  two",
        "",
        "Schöne Grüße",
        "",
    ]
    harness.store("msg-1", newline.join(lines).encode())
    harness.run(make_event())

    raw = sent_message(harness)
    header_block, rest = forwarder.split_message(raw)
    assert header_block.isascii()
    assert parse(raw)["Subject"] == "Grüße aus Köln"
    assert parse(raw)["To"].addresses[0].display_name == "Büro"
    assert f"X-Folded: one{newline}  two{newline}".encode() in header_block
    assert rest == f"{newline}Schöne Grüße{newline}".encode()


@pytest.mark.parametrize("header", ["From", "Reply-To", "Subject", "To", "X-Other"])
def test_an_encoded_line_break_cannot_add_a_header(harness: Harness, header: str) -> None:
    """A line break hidden in an encoded word stays inside its header when that header is encoded again."""
    value = "ö =?utf-8?q?a=0D=0ABcc:_x@example.com=0D=0A?= <jane@example.org>"
    sender = b"" if header == "From" else b"From: Jane <jane@example.org>\r\n"
    harness.store("msg-1", sender + f"{header}: {value}\r\n\r\nBody\r\n".encode())
    harness.run(make_event())

    header_block, _ = forwarder.split_message(sent_message(harness))
    assert header_block.isascii()
    names = {forwarder.field_name(field) for field in forwarder.header_fields(header_block)}
    assert names <= {"from", "reply-to", header.lower()}


def test_a_sender_without_a_display_name_uses_the_address(harness: Harness) -> None:
    """A bare address becomes the display name."""
    harness.store("msg-1", load("no_display_name.eml"))
    harness.run(make_event())
    message = parse(sent_message(harness))
    assert message["From"].addresses[0].display_name == "bob@example.net via webbpulse"
    assert message["Reply-To"].addresses[0].addr_spec == "bob@example.net"


def test_an_exact_route_wins(harness: Harness) -> None:
    """A recipient with its own route goes only to that route's destinations."""
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    assert harness.ses.requests[0]["Destination"] == {"ToAddresses": ["tyler.personal@gmail.com"]}


def test_a_catch_all_domain_route_matches_any_address_on_it(harness: Harness) -> None:
    """`@domain` catches every address on the domain that has no exact route."""
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event(recipients=("Anyone@Other.Example",)))
    assert harness.ses.requests[0]["Destination"] == {"ToAddresses": ["other@gmail.com"]}


def test_an_unrouted_address_falls_to_the_default(harness: Harness) -> None:
    """random@webbpulse.com has no route of its own and reaches the default destination."""
    harness.store("msg-1", load("non_ascii.eml"))
    result = harness.run(make_event(recipients=("random@webbpulse.com",)))
    assert result["outcome"] == "forwarded"
    assert harness.ses.requests[0]["Destination"] == {"ToAddresses": ["catchall@gmail.com"]}


def test_several_recipients_share_one_send_without_duplicates(harness: Harness) -> None:
    """Destinations are the de-duplicated union across recipients."""
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event(recipients=("tyler@webbpulse.com", "billing@webbpulse.com")))
    assert len(harness.ses.requests) == 1
    assert harness.ses.requests[0]["Destination"]["ToAddresses"] == ["tyler.personal@gmail.com", "accounts@gmail.com"]


def test_no_default_and_no_route_sends_nothing(caplog: pytest.LogCaptureFixture) -> None:
    """With an empty default an unmatched recipient is logged and not forwarded."""
    harness = Harness(routes={"routes": {"tyler@webbpulse.com": ["x@gmail.com"]}, "default": []})
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(recipients=("nobody@webbpulse.com",)))
    assert result["outcome"] == "unrouted"
    assert harness.ses.requests == []
    assert "forward_unrouted" in caplog.text


def test_a_destination_that_would_loop_is_skipped() -> None:
    """Neither the forwarding address nor a receiving address is ever a destination."""
    routes = {"routes": {"@webbpulse.com": ["forwarder@webbpulse.com", "tyler@webbpulse.com", "real@gmail.com"]}, "default": []}
    harness = Harness(routes=routes)
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    assert harness.ses.requests[0]["Destination"]["ToAddresses"] == ["real@gmail.com"]


def test_more_than_fifty_destinations_are_split_across_sends() -> None:
    """SES takes at most 50 recipients per call."""
    many = [f"user{index}@gmail.com" for index in range(120)]
    harness = Harness(routes={"routes": {}, "default": many})
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event())
    assert [len(r["Destination"]["ToAddresses"]) for r in harness.ses.requests] == [50, 50, 20]
    assert result.get("ses_message_ids") == ["ses-1", "ses-2", "ses-3"]


def test_the_configuration_set_is_optional() -> None:
    """It is named on the request only when configured."""
    harness = Harness()
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    assert "ConfigurationSetName" not in harness.ses.requests[0]

    harness = Harness(configuration_set="mail-forwarding")
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())
    assert harness.ses.requests[0].get("ConfigurationSetName") == "mail-forwarding"


def test_an_oversized_message_sends_a_notice_instead(caplog: pytest.LogCaptureFixture) -> None:
    """A message over the limit is not read whole; the destinations get a notice naming its S3 location."""
    original = load("multipart_attachment.eml")
    harness = Harness(max_message_bytes=200)
    harness.store("big-1", original)
    result = harness.run(make_event(message_id="big-1"))

    assert result["outcome"] == "too_large"
    assert len(harness.ses.requests) == 1
    notice = parse(sent_message(harness))
    assert notice["Subject"] == "[Too large to forward] Report attached"
    assert notice["From"].addresses[0].addr_spec == FROM_ADDRESS
    assert notice["Reply-To"].addresses[0].addr_spec == "alice@example.com"
    body = notice.get_content()
    assert "s3://mail-inbound/inbound/big-1" in body
    assert f"{len(original)} bytes (limit 200)" in body
    assert "forward_too_large" in caplog.text


def test_a_message_pushed_over_the_limit_by_the_rewrite_sends_a_notice() -> None:
    """The limit is checked again on the rewritten bytes."""
    original = load("no_display_name.eml")
    harness = Harness(max_message_bytes=len(original))
    harness.store("msg-1", original)
    rewritten = forwarder.rewrite(original, FROM_ADDRESS, "webbpulse")
    assert len(rewritten) > len(original)

    result = harness.run(make_event())
    assert result["outcome"] == "too_large"
    assert parse(sent_message(harness))["Subject"].startswith("[Too large to forward]")


def test_the_routing_document_is_cached_for_its_ttl() -> None:
    """One SSM read serves the container until the TTL passes."""
    now = [0.0]
    cache = forwarder.RoutingCache(clock=lambda: now[0])
    ssm = FakeSsm(ROUTES)

    cache.get(ssm, "/p", 60)
    cache.get(ssm, "/p", 60)
    assert ssm.reads == 1

    now[0] = 61.0
    cache.get(ssm, "/p", 60)
    assert ssm.reads == 2


def test_a_routing_change_is_picked_up_without_a_deploy() -> None:
    """After the TTL a new parameter value routes the next message."""
    now = [0.0]
    harness = Harness()
    harness.cache = forwarder.RoutingCache(clock=lambda: now[0])
    harness.store("msg-1", load("plain.eml"))
    harness.run(make_event())

    harness.ssm.value = '{"routes": {"tyler@webbpulse.com": ["new@gmail.com"]}, "default": []}'
    now[0] = 120.0
    harness.run(make_event())
    assert harness.ses.requests[-1]["Destination"]["ToAddresses"] == ["new@gmail.com"]


@pytest.mark.parametrize(
    "text",
    [
        "not json",
        "[]",
        '{"routes": []}',
        '{"routes": {"nobody": ["a@gmail.com"]}}',
        '{"routes": {"a@b.com": "a@gmail.com"}}',
        '{"default": ["not-an-address"]}',
    ],
)
def test_a_malformed_routing_document_is_rejected(text: str) -> None:
    """A bad document raises rather than silently forwarding nowhere."""
    with pytest.raises(ValueError):
        forwarder.Routing.parse(text)


def test_route_keys_are_case_insensitive() -> None:
    """Keys and recipients are compared lowercased."""
    routing = forwarder.Routing.parse('{"routes": {"Tyler@WebbPulse.com": ["a@gmail.com"]}, "default": []}')
    assert routing.destinations_for("TYLER@webbpulse.COM") == ("a@gmail.com",)


def test_config_reads_the_environment() -> None:
    """The handler's settings come from the variables Terraform sets."""
    config = forwarder.Config.from_env(
        {
            "MAIL_BUCKET": "b",
            "MAIL_PREFIX": "inbound/",
            "ROUTES_PARAMETER": "/p",
            "FROM_ADDRESS": FROM_ADDRESS,
            "FROM_LABEL": "webbpulse",
            "CONFIGURATION_SET_NAME": "",
            "MAX_MESSAGE_BYTES": "1000",
            "ROUTES_TTL_SECONDS": "30",
        }
    )
    assert config.configuration_set is None
    assert config.max_message_bytes == 1000
    assert config.routes_ttl_seconds == 30


def test_the_handler_wires_the_environment_and_clients(monkeypatch: pytest.MonkeyPatch) -> None:
    """`handler` builds the config from the environment and uses the shared clients and cache."""
    harness = Harness()
    harness.store("msg-1", load("plain.eml"))
    for key, value in {
        "MAIL_BUCKET": "mail-inbound",
        "MAIL_PREFIX": "inbound/",
        "ROUTES_PARAMETER": "/mail/forwarder/routes",
        "FROM_ADDRESS": FROM_ADDRESS,
        "FROM_LABEL": "webbpulse",
    }.items():
        monkeypatch.setenv(key, value)
    monkeypatch.setattr(forwarder, "_clients", lambda: forwarder.Clients(s3=harness.s3, ses=harness.ses, ssm=harness.ssm))
    monkeypatch.setattr(forwarder, "_cache", forwarder.RoutingCache())

    assert forwarder.handler(make_event(), None)["outcome"] == "forwarded"
    assert len(harness.ses.requests) == 1


def test_real_boto3_clients_satisfy_the_client_protocols() -> None:
    """The clients the handler builds in Lambda provide every operation the forwarder calls."""
    boto3 = pytest.importorskip("boto3")
    session = boto3.session.Session(region_name="us-east-1", aws_access_key_id="x", aws_secret_access_key="x")
    assert isinstance(session.client("s3"), forwarder.S3Client)
    assert isinstance(session.client("sesv2"), forwarder.SesClient)
    assert isinstance(session.client("ssm"), forwarder.SsmClient)


def test_a_client_missing_an_operation_is_rejected() -> None:
    """A client that cannot serve the forwarder fails at startup, not mid-message."""
    with pytest.raises(TypeError):
        forwarder._require(object(), forwarder.S3Client)


@pytest.mark.parametrize(
    ("routes", "destination"),
    [
        ({"routes": {"tyler+mail-prod@webbpulse.com": ["root@gmail.com"]}, "default": ["catchall@gmail.com"]}, "root@gmail.com"),
        ({"routes": {"@webbpulse.com": ["domain@gmail.com"]}, "default": ["catchall@gmail.com"]}, "domain@gmail.com"),
        ({"routes": {}, "default": ["catchall@gmail.com"]}, "catchall@gmail.com"),
    ],
)
def test_a_plus_addressed_recipient_is_forwarded_with_from_rewritten_and_reply_to_kept(routes: dict[str, object], destination: str) -> None:
    """AWS root mail goes to plus-addresses, so `tyler+mail-prod@` must route like any address and stay repliable."""
    harness = Harness(routes=routes)
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(recipients=("tyler+mail-prod@webbpulse.com",)))

    assert result["outcome"] == "forwarded"
    assert harness.ses.requests[0]["Destination"] == {"ToAddresses": [destination]}
    message = parse(sent_message(harness))
    assert message["From"].addresses[0].addr_spec == FROM_ADDRESS
    assert message["From"].addresses[0].display_name == "Jane Doe via webbpulse"
    assert message["Reply-To"].addresses[0].addr_spec == "jane@example.org"


MICROSOFT_FROM = ("Microsoft <microsoft-noreply@microsoft.com>",)


@pytest.mark.parametrize(
    "from_header",
    [MICROSOFT_FROM, ("Azure <no-reply@billing.microsoft.com>",), ("MICROSOFT-NOREPLY@MICROSOFT.COM",)],
)
def test_a_spam_fail_from_an_authenticated_trusted_domain_is_forwarded(from_header: tuple[str, ...], caplog: pytest.LogCaptureFixture) -> None:
    """Spam FAIL is excused when DMARC passes and the From domain, or its parent, is trusted."""
    harness = Harness(trusted_sender_domains=("microsoft.com",))
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(spam="FAIL", from_header=from_header))

    assert result["outcome"] == "forwarded"
    assert len(harness.ses.requests) == 1
    assert "forward_spam_excused" in caplog.text


@pytest.mark.parametrize(
    ("dmarc", "from_header"),
    [
        ("GRAY", MICROSOFT_FROM),
        ("FAIL", MICROSOFT_FROM),
        ("PROCESSING_FAILED", MICROSOFT_FROM),
        ("PASS", ("Lookalike <noreply@evilmicrosoft.com>",)),
        ("PASS", ("Spoof <noreply@microsoft.com.evil.example>",)),
        ("PASS", ("Jane Doe <jane@example.org>",)),
        ("PASS", ()),
        ("PASS", ("a@microsoft.com", "b@evil.example")),
        ("PASS", ("a@microsoft.com, b@evil.example",)),
        ("PASS", ("not an address",)),
    ],
)
def test_a_spam_fail_without_an_authenticated_trusted_sender_is_dropped(dmarc: str, from_header: tuple[str, ...]) -> None:
    """Spam FAIL still drops unless DMARC passes for exactly one From address on a trusted domain."""
    harness = Harness(trusted_sender_domains=("microsoft.com",))
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(spam="FAIL", dmarc=dmarc, from_header=from_header))

    assert result["outcome"] == "dropped"
    assert harness.ses.requests == []


def test_a_virus_from_a_trusted_domain_is_still_dropped() -> None:
    """A trusted, authenticated sender never excuses a virus verdict."""
    harness = Harness(trusted_sender_domains=("microsoft.com",))
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(spam="FAIL", virus="FAIL", from_header=MICROSOFT_FROM))

    assert result["outcome"] == "dropped"
    assert result.get("failed") == ["spamVerdict", "virusVerdict"]
    assert harness.ses.requests == []


def test_without_trusted_domains_a_spam_fail_drops_even_when_dmarc_passes() -> None:
    """The default configuration keeps dropping every spam FAIL."""
    harness = Harness()
    harness.store("msg-1", load("plain.eml"))
    result = harness.run(make_event(spam="FAIL", from_header=MICROSOFT_FROM))

    assert result["outcome"] == "dropped"


def test_config_reads_trusted_sender_domains() -> None:
    """TRUSTED_SENDER_DOMAINS is split on commas, trimmed and lowercased; unset means none."""
    base = {"MAIL_BUCKET": "b", "ROUTES_PARAMETER": "/p", "FROM_ADDRESS": FROM_ADDRESS, "FROM_LABEL": "webbpulse"}
    config = forwarder.Config.from_env({**base, "TRUSTED_SENDER_DOMAINS": " Microsoft.com ,,github.com "})

    assert config.trusted_sender_domains == ("microsoft.com", "github.com")
    assert forwarder.Config.from_env(base).trusted_sender_domains == ()


STORE_ONLY: tuple[str, ...] = ("flagvane-staging@webbpulse.com",)


@pytest.mark.parametrize("recipient", ["flagvane-staging@webbpulse.com", "Flagvane-Staging+invite@WebbPulse.com"])
def test_a_store_only_address_is_never_forwarded(recipient: str, caplog: pytest.LogCaptureFixture) -> None:
    """A store-only test inbox, plus-addressed or not, sends nothing though the default would catch it."""
    harness = Harness(store_only_addresses=STORE_ONLY)
    harness.store("msg-1", load("plain.eml"))

    result = harness.run(make_event(recipients=(recipient,)))

    assert result["outcome"] == "store_only"
    assert harness.ses.requests == []
    assert "forward_store_only" in caplog.text


def test_the_default_route_no_longer_catches_a_store_only_address() -> None:
    """Alongside a routed recipient, the store-only one contributes no destination of its own."""
    harness = Harness(
        routes={"routes": {"tyler@webbpulse.com": ["tyler.personal@gmail.com"]}, "default": ["catchall@gmail.com"]},
        store_only_addresses=STORE_ONLY,
    )
    harness.store("msg-1", load("plain.eml"))

    result = harness.run(make_event(recipients=("flagvane-staging@webbpulse.com", "tyler@webbpulse.com")))

    assert result["outcome"] == "forwarded"
    assert harness.ses.requests[0]["Destination"] == {"ToAddresses": ["tyler.personal@gmail.com"]}


def test_an_empty_route_stores_the_message_without_forwarding() -> None:
    """A route to an empty list beats the default: the parser accepts it and nothing is sent."""
    document: dict[str, object] = {"routes": {"flagvane-staging@webbpulse.com": []}, "default": ["all@gmail.com"]}
    routing = forwarder.Routing.parse(json.dumps(document))
    harness = Harness(routes=document)
    harness.store("msg-1", load("plain.eml"))

    result = harness.run(make_event(recipients=("flagvane-staging@webbpulse.com",)))

    assert routing.destinations_for("flagvane-staging@webbpulse.com") == ()
    assert result["outcome"] == "unrouted"
    assert harness.ses.requests == []


def test_config_reads_store_only_addresses() -> None:
    """STORE_ONLY_ADDRESSES is split on commas, lowercased and stripped of plus tags; unset means none."""
    base = {"MAIL_BUCKET": "b", "ROUTES_PARAMETER": "/p", "FROM_ADDRESS": FROM_ADDRESS, "FROM_LABEL": "webbpulse"}
    config = forwarder.Config.from_env({**base, "STORE_ONLY_ADDRESSES": " A-Staging@WebbPulse.com ,,b+x@example.com "})

    assert config.store_only_addresses == ("a-staging@webbpulse.com", "b@example.com")
    assert forwarder.Config.from_env(base).store_only_addresses == ()


def message_from(from_header: str) -> bytes:
    """A minimal message with the given From header.

    Args:
        from_header: The From header value.

    Returns:
        The message bytes.
    """
    lines = [f"From: {from_header}", "To: tyler@webbpulse.com", "Subject: Private subject", "", "Private body", ""]
    return "\r\n".join(lines).encode()


def spam_reports(caplog: pytest.LogCaptureFixture) -> list[dict[str, object]]:
    """The report-only spam rule log lines, parsed.

    Args:
        caplog: The captured log.

    Returns:
        One dict per line, in order.
    """
    lines: list[dict[str, object]] = [json.loads(record.getMessage()) for record in caplog.records]
    return [line for line in lines if line["event"] == "spam_rule_would_hold"]


def reported_rules(from_header: str, dmarc: str, caplog: pytest.LogCaptureFixture) -> list[object]:
    """Forward one message and return the rules reported, checking that it was still sent whole.

    Args:
        from_header: The From header value.
        dmarc: dmarcVerdict status.
        caplog: The captured log.

    Returns:
        The reported rule names, in order.
    """
    harness = Harness()
    raw = message_from(from_header)
    harness.store("msg-1", raw)
    result = harness.run(make_event(dmarc=dmarc))

    assert result["outcome"] == "forwarded"
    assert sent_message(harness) == forwarder.rewrite(raw, FROM_ADDRESS, "webbpulse")
    return [line["rule"] for line in spam_reports(caplog)]


@pytest.mark.parametrize(
    "from_header",
    [
        "AWS Support Team <notice@example.com>",
        '"Amazon Web Services" <notice@example.com>',
        "=?utf-8?b?QVdTIFN1cHBvcnQ=?= <notice@example.com>",
        "=?utf-8?b?77yh77y377yzIFN1cHBvcnQ=?= <notice@example.com>",
        "GitHub <notice@example.net>",
        "Google Security <notice@example.net>",
        "Microsoft account team <notice@example.net>",
        "AWS Support <notice@amazon.com.example.net>",
        "AWS Support <notice@notamazon.com>",
    ],
)
def test_a_brand_name_from_another_domain_is_reported_and_forwarded(
    from_header: str, caplog: pytest.LogCaptureFixture
) -> None:
    """A display name claiming a brand is reported when the From domain is not the brand's."""
    assert reported_rules(from_header, "PASS", caplog) == ["brand_impersonation"]


@pytest.mark.parametrize(
    "domain",
    [
        "amazon.com",
        "aws.com",
        "sns.amazonaws.com",
        "amazonses.com",
        "registrar.amazon",
        "marketplace.aws",
        "AMAZON.com",
    ],
)
def test_a_brand_name_from_its_own_domain_is_not_reported(domain: str, caplog: pytest.LogCaptureFixture) -> None:
    """Amazon's own domains and their subdomains may use its name, whatever the DMARC verdict."""
    assert reported_rules(f"Amazon Web Services <notice@{domain}>", "GRAY", caplog) == []


@pytest.mark.parametrize(
    "from_header", ["Paws and Claws <notice@example.com>", "Jane Doe <jane@example.com>", "jane@example.com"]
)
def test_an_ordinary_sender_without_a_dmarc_policy_is_not_reported(
    from_header: str, caplog: pytest.LogCaptureFixture
) -> None:
    """A missing DMARC policy is no signal by itself, and AWS matches only as a whole word."""
    assert reported_rules(from_header, "GRAY", caplog) == []


def test_impersonation_without_a_dmarc_policy_reports_both_rules(caplog: pytest.LogCaptureFixture) -> None:
    """SES's GRAY verdict, no usable DMARC record, adds the stronger rule."""
    rules = reported_rules("AWS Support Team <notice@example.com>", "GRAY", caplog)
    assert rules == ["brand_impersonation", "brand_impersonation_no_dmarc"]


@pytest.mark.parametrize(
    "domain",
    ["trysomebrand.example", "usesomebrand.co.example", "mail.meetsomebrand.example", "somebrandworks.example"],
)
def test_a_rotating_campaign_domain_is_reported(domain: str, caplog: pytest.LogCaptureFixture) -> None:
    """A try, use or meet prefix, or a works suffix, on any label before the last is reported."""
    assert reported_rules(f"Jane Doe <jane@{domain}>", "PASS", caplog) == ["rotating_prefix_domain"]


@pytest.mark.parametrize(
    "domain", ["users.example.com", "meetings.example.com", "networks.example.com", "example.meetsomebrand"]
)
def test_a_common_word_is_not_a_rotating_campaign_domain(domain: str, caplog: pytest.LogCaptureFixture) -> None:
    """Short words that happen to share a prefix or suffix, and the last label, do not match."""
    assert reported_rules(f"Jane Doe <jane@{domain}>", "PASS", caplog) == []


def test_a_spam_report_carries_only_the_rule_and_the_domain(caplog: pytest.LogCaptureFixture) -> None:
    """No address, name, subject, body or message id reaches the report line."""
    reported_rules("AWS Support Team <notice@example.com>", "PASS", caplog)
    assert spam_reports(caplog) == [
        {"event": "spam_rule_would_hold", "rule": "brand_impersonation", "sender_domain": "example.com"}
    ]


def test_an_oversized_message_is_reported_and_its_notice_sent(caplog: pytest.LogCaptureFixture) -> None:
    """The rules also run for a message that is replaced by a notice."""
    harness = Harness(max_message_bytes=10)
    harness.store("msg-1", message_from("AWS Support Team <notice@example.com>"))
    result = harness.run(make_event())

    assert result["outcome"] == "too_large"
    assert len(harness.ses.requests) == 1
    assert [line["rule"] for line in spam_reports(caplog)] == ["brand_impersonation"]


def test_a_dropped_message_is_not_reported(caplog: pytest.LogCaptureFixture) -> None:
    """A message the verdicts already drop is not counted as one the rules would hold."""
    harness = Harness()
    harness.store("msg-1", message_from("AWS Support Team <notice@example.com>"))
    assert harness.run(make_event(dmarc="FAIL"))["outcome"] == "dropped"
    assert spam_reports(caplog) == []


def test_a_message_without_a_sender_is_forwarded_unreported(caplog: pytest.LogCaptureFixture) -> None:
    """With no readable From domain there is nothing to report."""
    assert reported_rules("AWS Support Team", "GRAY", caplog) == []


@pytest.mark.parametrize(
    ("limit", "outcome"), [(forwarder.SES_V2_MAX_MESSAGE_BYTES, "forwarded"), (10, "too_large")]
)
def test_a_failing_spam_rule_neither_stops_nor_repeats_the_forward(
    limit: int, outcome: str, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """A rule that raises is logged by type only, and the message is sent exactly once."""

    def fail(display_name: str, domain: str, receipt: forwarder.Receipt) -> list[forwarder.SpamRule]:
        """Stand in for a broken rule whose error text holds the sender."""
        raise RuntimeError(f"{display_name} {domain} {receipt}")

    monkeypatch.setattr(forwarder, "matching_spam_rules", fail)
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", message_from("AWS Support Team <notice@example.com>"))

    assert harness.run(make_event())["outcome"] == outcome
    assert len(harness.ses.requests) == 1
    lines: list[dict[str, object]] = [json.loads(record.getMessage()) for record in caplog.records]
    assert [line for line in lines if line["event"] == "spam_rules_failed"] == [{"event": "spam_rules_failed", "error": "RuntimeError"}]


@pytest.mark.parametrize("limit", [forwarder.SES_V2_MAX_MESSAGE_BYTES, 10])
def test_spam_rules_are_evaluated_before_the_send(
    limit: int, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """The rule is already reported when the send is attempted."""
    harness = Harness(max_message_bytes=limit)
    harness.store("msg-1", message_from("AWS Support Team <notice@example.com>"))
    reported_at_send: list[int] = []
    send_email = harness.ses.send_email

    def record_then_send(**request: Unpack[forwarder.SendEmailRequest]) -> forwarder.SendEmailOutput:
        """Note how many rules were reported, then send."""
        reported_at_send.append(len(spam_reports(caplog)))
        return send_email(**request)

    monkeypatch.setattr(harness.ses, "send_email", record_then_send)
    harness.run(make_event())
    assert reported_at_send == [1]
