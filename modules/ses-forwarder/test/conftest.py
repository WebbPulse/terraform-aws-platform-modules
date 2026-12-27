"""Shared fixtures for the forwarder suite: fixture messages, an SES event, and fake clients."""

import io
import json
import sys
from collections.abc import Sequence
from pathlib import Path
from typing import Unpack

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lambda" / "forwarder"))

import forwarder  # noqa: E402

FIXTURES: Path = Path(__file__).resolve().parent / "fixtures"
FROM_ADDRESS: str = "forwarder@webbpulse.com"
FROM_LABEL: str = "webbpulse"
ROUTES: dict[str, object] = {
    "routes": {
        "tyler@webbpulse.com": ["tyler.personal@gmail.com"],
        "billing@webbpulse.com": ["tyler.personal@gmail.com", "accounts@gmail.com"],
        "@other.example": ["other@gmail.com"],
    },
    "default": ["catchall@gmail.com"],
}


def load(name: str, crlf: bool = True) -> bytes:
    """Read a fixture message, converting it to CRLF line endings as SES stores it.

    Args:
        name: File name under `fixtures/`.
        crlf: Convert LF to CRLF when true.

    Returns:
        The message bytes.
    """
    raw = (FIXTURES / name).read_bytes().replace(b"\r\n", b"\n")
    return raw.replace(b"\n", b"\r\n") if crlf else raw


def make_event(
    message_id: str = "msg-1",
    recipients: Sequence[str] = ("tyler@webbpulse.com",),
    spam: str = "PASS",
    virus: str = "PASS",
    dmarc: str = "PASS",
    from_header: Sequence[str] = ("Jane Doe <jane@example.org>",),
) -> forwarder.SesEvent:
    """Build an SES receipt event as the Lambda action delivers it.

    Args:
        message_id: The SES message id, which is also the S3 key suffix.
        recipients: Receipt recipients.
        spam: spamVerdict status.
        virus: virusVerdict status.
        dmarc: dmarcVerdict status.
        from_header: The From values SES parsed into `commonHeaders`.

    Returns:
        The event dict.
    """
    return {
        "Records": [
            {
                "eventSource": "aws:ses",
                "eventVersion": "1.0",
                "ses": {
                    "mail": {
                        "messageId": message_id,
                        "source": "jane@example.org",
                        "destination": list(recipients),
                        "commonHeaders": {"from": list(from_header)},
                    },
                    "receipt": {
                        "recipients": list(recipients),
                        "spamVerdict": {"status": spam},
                        "virusVerdict": {"status": virus},
                        "spfVerdict": {"status": "PASS"},
                        "dkimVerdict": {"status": "PASS"},
                        "dmarcVerdict": {"status": dmarc},
                        "action": {"type": "Lambda", "invocationType": "Event"},
                    },
                },
            }
        ]
    }


class FakeS3:
    """In-memory stand-in for the S3 client's `get_object`."""

    def __init__(self, objects: dict[tuple[str, str], bytes]) -> None:
        """Store the objects.

        Args:
            objects: Mapping of (bucket, key) to bytes.
        """
        self.objects: dict[tuple[str, str], bytes] = objects
        self.calls: list[tuple[str, str]] = []

    def get_object(self, *, Bucket: str, Key: str) -> forwarder.GetObjectOutput:
        """Return a streaming body for a stored object.

        Args:
            Bucket: Bucket name.
            Key: Object key.

        Returns:
            A dict with `Body` and `ContentLength`.
        """
        self.calls.append((Bucket, Key))
        data = self.objects[(Bucket, Key)]
        return {"Body": io.BytesIO(data), "ContentLength": len(data)}


class FakeSes:
    """Records every SES v2 `send_email` request."""

    def __init__(self) -> None:
        """Start with no requests."""
        self.requests: list[forwarder.SendEmailRequest] = []

    def send_email(self, **request: Unpack[forwarder.SendEmailRequest]) -> forwarder.SendEmailOutput:
        """Record a request.

        Args:
            **request: The SendEmail parameters.

        Returns:
            A response carrying a message id.
        """
        self.requests.append(request)
        return {"MessageId": f"ses-{len(self.requests)}"}


class FakeSsm:
    """Serves one routing document and counts reads."""

    def __init__(self, document: str | dict[str, object]) -> None:
        """Store the document.

        Args:
            document: The routing document, as a dict or a raw string.
        """
        self.value: str = document if isinstance(document, str) else json.dumps(document)
        self.reads: int = 0

    def get_parameter(self, *, Name: str) -> forwarder.GetParameterOutput:
        """Return the stored value.

        Args:
            Name: Parameter name, ignored.

        Returns:
            A GetParameter shaped response.
        """
        self.reads += 1
        return {"Parameter": {"Value": self.value}}


class Harness:
    """Wires a config, fake clients and a fresh cache around `forwarder.forward`."""

    def __init__(
        self,
        routes: str | dict[str, object] = ROUTES,
        max_message_bytes: int = forwarder.SES_V2_MAX_MESSAGE_BYTES,
        configuration_set: str | None = None,
        trusted_sender_domains: tuple[str, ...] = (),
        store_only_addresses: tuple[str, ...] = (),
    ) -> None:
        """Create the harness.

        Args:
            routes: Routing document served from SSM.
            max_message_bytes: Size limit under test.
            configuration_set: Configuration set name, or None.
            trusted_sender_domains: Domains whose spam verdict DMARC can excuse.
            store_only_addresses: Addresses kept in the bucket and never forwarded.
        """
        self.config: forwarder.Config = forwarder.Config(
            bucket="mail-inbound",
            prefix="inbound/",
            routes_parameter="/mail/forwarder/routes",
            from_address=FROM_ADDRESS,
            from_label=FROM_LABEL,
            configuration_set=configuration_set,
            max_message_bytes=max_message_bytes,
            trusted_sender_domains=trusted_sender_domains,
            store_only_addresses=store_only_addresses,
        )
        self.s3: FakeS3 = FakeS3({})
        self.ses: FakeSes = FakeSes()
        self.ssm: FakeSsm = FakeSsm(routes)
        self.cache: forwarder.RoutingCache = forwarder.RoutingCache()

    def store(self, message_id: str, raw: bytes) -> None:
        """Put a raw message where the S3 action would have written it.

        Args:
            message_id: SES message id.
            raw: Message bytes.
        """
        self.s3.objects[(self.config.bucket, f"{self.config.prefix}{message_id}")] = raw

    def run(self, event: forwarder.SesEvent) -> forwarder.ForwardResult:
        """Invoke the forwarder.

        Args:
            event: The SES event.

        Returns:
            The forwarder result.
        """
        return forwarder.forward(event, self.config, self.s3, self.ses, self.ssm, self.cache)


@pytest.fixture
def harness() -> Harness:
    """A harness with the default routes."""
    return Harness()
