"""Placeholder web application lambda-api ships until a product's first deploy.

The Lambda Web Adapter's readiness probe is answered with 200 so init completes. Every request the
adapter forwards from an invocation carries its x-amzn-lambda-context header and is refused: an
HTTP request gets a 503, and an event on the pass-through path has its connection dropped, so the
invocation fails and the event source retries it instead of losing it.
"""

from __future__ import annotations

import http.server
import json
import os
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from collections.abc import Mapping

FORWARDED_HEADERS: tuple[str, ...] = ("x-amzn-lambda-context", "x-amzn-request-context")
DEFAULT_EVENT_PATH: str = "/events"
DEFAULT_PORT: int = 8080
NOT_DEPLOYED_MESSAGE: str = "This function still runs the lambda-api placeholder: the product's deploy job has not shipped code to it yet."


def listen_port(environ: Mapping[str, str]) -> int:
    """Pick the port the adapter forwards to.

    Args:
        environ: The process environment.

    Returns:
        AWS_LWA_PORT, else PORT, else 8080.
    """
    return int(environ.get("AWS_LWA_PORT") or environ.get("PORT") or DEFAULT_PORT)


def event_path(environ: Mapping[str, str]) -> str:
    """Name the path the adapter posts non-HTTP events to.

    Args:
        environ: The process environment.

    Returns:
        AWS_LWA_PASS_THROUGH_PATH, else the adapter's default /events.
    """
    return environ.get("AWS_LWA_PASS_THROUGH_PATH") or DEFAULT_EVENT_PATH


def is_forwarded(headers: Mapping[str, str]) -> bool:
    """Tell an invocation the adapter forwarded from the adapter's own readiness probe.

    Args:
        headers: The request headers.

    Returns:
        True when the request carries a header the adapter adds to forwarded invocations.
    """
    present = {name.lower() for name in headers}
    return any(name in present for name in FORWARDED_HEADERS)


class PlaceholderHandler(http.server.BaseHTTPRequestHandler):
    """Answer the readiness probe and refuse every forwarded invocation."""

    def answer(self) -> None:
        """Respond to one request of any method."""
        if not is_forwarded(self.headers):
            self.send_json(200, {"status": "placeholder"})
            return
        if self.path.split("?", 1)[0] == event_path(os.environ):
            self.close_connection = True
            return
        self.send_json(503, {"message": NOT_DEPLOYED_MESSAGE})

    def send_json(self, status: int, payload: Mapping[str, str]) -> None:
        """Write a JSON response.

        Args:
            status: The HTTP status code.
            payload: The JSON object to send as the body.
        """
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if status == 503:
            self.send_header("Retry-After", "60")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    do_GET = answer  # noqa: N815
    do_HEAD = answer  # noqa: N815
    do_POST = answer  # noqa: N815
    do_PUT = answer  # noqa: N815
    do_PATCH = answer  # noqa: N815
    do_DELETE = answer  # noqa: N815
    do_OPTIONS = answer  # noqa: N815


def main() -> None:
    """Serve the placeholder on the adapter's port until the process is stopped."""
    server = http.server.ThreadingHTTPServer(
        ("127.0.0.1", listen_port(os.environ)), PlaceholderHandler
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
