"""Tests for the lambda-api placeholder web application."""

import http.client
import http.server
import importlib.util
import json
import pathlib
import sys
import threading
from collections.abc import Iterator

import pytest

sys.dont_write_bytecode = True

SOURCE = pathlib.Path(__file__).parent / "package" / "lambda_api_placeholder.py"
SPEC = importlib.util.spec_from_file_location("lambda_api_placeholder", SOURCE)
assert SPEC is not None
assert SPEC.loader is not None
placeholder = importlib.util.module_from_spec(SPEC)
sys.modules["lambda_api_placeholder"] = placeholder
SPEC.loader.exec_module(placeholder)

FORWARDED = {"x-amzn-lambda-context": "{}"}


@pytest.fixture
def server() -> Iterator[http.server.ThreadingHTTPServer]:
    """Run the placeholder on an ephemeral local port for one test.

    Yields:
        The running server.
    """
    httpd = http.server.ThreadingHTTPServer(
        ("127.0.0.1", 0), placeholder.PlaceholderHandler
    )
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    yield httpd
    httpd.shutdown()
    httpd.server_close()


def request(
    httpd: http.server.ThreadingHTTPServer,
    method: str,
    path: str,
    headers: dict[str, str],
) -> tuple[int, dict[str, str], bytes]:
    """Send one request to the server.

    Args:
        httpd: The running server.
        method: The HTTP method.
        path: The request path.
        headers: Extra request headers.

    Returns:
        The status, the response headers and the body.
    """
    conn = http.client.HTTPConnection("127.0.0.1", httpd.server_address[1], timeout=5)
    try:
        conn.request(
            method, path, body=b"{}" if method == "POST" else None, headers=headers
        )
        response = conn.getresponse()
        return response.status, dict(response.getheaders()), response.read()
    finally:
        conn.close()


def test_the_readiness_probe_is_answered_with_200(
    server: http.server.ThreadingHTTPServer,
) -> None:
    """The adapter's probe carries no invocation header and must pass, so init completes."""
    status, _, body = request(server, "GET", "/health", {})

    assert status == 200
    assert json.loads(body) == {"status": "placeholder"}


def test_a_forwarded_http_request_is_refused_with_503(
    server: http.server.ThreadingHTTPServer,
) -> None:
    """A real request must never look deployed: /health answers 503 with a Retry-After."""
    status, headers, body = request(server, "GET", "/health?x=1", FORWARDED)

    assert status == 503
    assert headers["Retry-After"] == "60"
    assert "placeholder" in json.loads(body)["message"]


def test_the_request_context_header_alone_marks_a_forwarded_request(
    server: http.server.ThreadingHTTPServer,
) -> None:
    """Either adapter header marks an invocation."""
    status, _, _ = request(
        server, "POST", "/api/items", {"X-Amzn-Request-Context": "{}"}
    )

    assert status == 503


def test_an_event_on_the_default_pass_through_path_drops_the_connection(
    server: http.server.ThreadingHTTPServer,
) -> None:
    """A queue or stream event must fail the invocation so it is retried, not consumed."""
    with pytest.raises((http.client.RemoteDisconnected, ConnectionResetError)):
        request(server, "POST", "/events", FORWARDED)


def test_an_event_on_a_configured_pass_through_path_drops_the_connection(
    server: http.server.ThreadingHTTPServer, monkeypatch: pytest.MonkeyPatch
) -> None:
    """AWS_LWA_PASS_THROUGH_PATH moves the path that fails."""
    monkeypatch.setenv("AWS_LWA_PASS_THROUGH_PATH", "/queue")

    with pytest.raises((http.client.RemoteDisconnected, ConnectionResetError)):
        request(server, "POST", "/queue", FORWARDED)
    status, _, _ = request(server, "POST", "/events", FORWARDED)
    assert status == 503


def test_listen_port_prefers_the_adapter_port() -> None:
    """The adapter's AWS_LWA_PORT wins over PORT, and 8080 is the fallback."""
    assert placeholder.listen_port({"AWS_LWA_PORT": "9000", "PORT": "7000"}) == 9000
    assert placeholder.listen_port({"PORT": "7000"}) == 7000
    assert placeholder.listen_port({}) == 8080
