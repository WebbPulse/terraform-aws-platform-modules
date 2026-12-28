import copy
import importlib.util
import io
import json
import pathlib
import sys
import types
from collections.abc import Callable

import pytest

FUNCTION = "example-test-api"
HEALTH_EVENT = '{"rawPath": "/health"}'


class ClientError(Exception):
    """Stand-in for botocore's ClientError carrying the same response shape."""

    def __init__(self, code: str) -> None:
        """Build an error with the given Lambda error code.

        Args:
            code: The AWS error code, such as ResourceConflictException.
        """
        super().__init__(code)
        self.response = {"Error": {"Code": code}}


class FakeLambda:
    """In-memory Lambda client holding one function, its versions and its aliases."""

    def __init__(self) -> None:
        """Start with version 1 live and $LATEST identical to it."""
        settings = {
            "FunctionName": FUNCTION,
            "CodeSha256": "code-a",
            "Environment": {"Variables": {"ISSUER": "old"}},
            "MemorySize": 1024,
            "State": "Active",
            "LastUpdateStatus": "Successful",
        }
        self.configurations = {"$LATEST": settings | {"RevisionId": "latest-1"}, "1": copy.deepcopy(settings)}
        self.aliases = {"live": {"FunctionVersion": "1", "RevisionId": "live-1"}}
        self.new_version_state = "Active"
        self.health_response: dict[str, object] = {}
        self.health_body = b'{"statusCode": 200}'
        self.failures: dict[str, list[str]] = {}
        self.calls: list[tuple[str, dict[str, object]]] = []

    def record(self, operation: str, arguments: dict[str, object]) -> None:
        """Record a call and raise the next failure queued for it.

        Args:
            operation: The boto3 method name.
            arguments: The keyword arguments it was called with.

        Raises:
            ClientError: If a failure is queued for the operation.
        """
        self.calls.append((operation, arguments))
        if self.failures.get(operation):
            raise ClientError(self.failures[operation].pop(0))

    def called(self, operation: str) -> list[dict[str, object]]:
        """List the arguments of every call to one operation.

        Args:
            operation: The boto3 method name.

        Returns:
            The keyword arguments of each call, in order.
        """
        return [arguments for name, arguments in self.calls if name == operation]

    def get_function_configuration(self, **arguments: str) -> dict[str, object]:
        """Return the configuration of $LATEST or a version."""
        self.record("get_function_configuration", arguments)
        return copy.deepcopy(self.configurations[arguments.get("Qualifier", "$LATEST")])

    def get_alias(self, **arguments: str) -> dict[str, object]:
        """Return one alias."""
        self.record("get_alias", arguments)
        return copy.deepcopy(self.aliases[arguments["Name"]])

    def publish_version(self, **arguments: str) -> dict[str, object]:
        """Freeze $LATEST into the next version."""
        self.record("publish_version", arguments)
        version = str(len(self.configurations))
        self.configurations[version] = self.configurations["$LATEST"] | {"State": self.new_version_state}
        return {"Version": version}

    def invoke(self, **arguments: object) -> dict[str, object]:
        """Answer a health check."""
        self.record("invoke", arguments)
        return {"Payload": io.BytesIO(self.health_body), **self.health_response}

    def update_alias(self, **arguments: str) -> None:
        """Move an alias."""
        self.record("update_alias", arguments)
        self.aliases[arguments["Name"]] = {"FunctionVersion": arguments["FunctionVersion"], "RevisionId": "moved"}

    def change_environment(self) -> None:
        """Change $LATEST the way a settings-only Terraform apply does."""
        self.configurations["$LATEST"]["Environment"] = {"Variables": {"ISSUER": "new-value"}}


class Clock:
    """A clock that only advances when the code under test sleeps."""

    def __init__(self) -> None:
        """Start at zero with nothing scheduled."""
        self.now = 0.0
        self.on_sleep: Callable[[], None] = lambda: None

    def monotonic(self) -> float:
        """Return the current time."""
        return self.now

    def sleep(self, seconds: float) -> None:
        """Advance the clock and run the scheduled side effect.

        Args:
            seconds: How far to advance.
        """
        self.now += seconds
        self.on_sleep()


@pytest.fixture
def client() -> FakeLambda:
    """Provide a fake Lambda client."""
    return FakeLambda()


@pytest.fixture
def clock() -> Clock:
    """Provide a fake clock."""
    return Clock()


@pytest.fixture
def publisher(client: FakeLambda, clock: Clock, monkeypatch: pytest.MonkeyPatch) -> types.ModuleType:
    """Load the settings publisher against the fakes, without boto3 installed."""
    boto3 = types.ModuleType("boto3")
    monkeypatch.setattr(boto3, "client", lambda *_args, **_kwargs: client, raising=False)
    config = types.ModuleType("botocore.config")
    monkeypatch.setattr(config, "Config", lambda **_kwargs: None, raising=False)
    exceptions = types.ModuleType("botocore.exceptions")
    monkeypatch.setattr(exceptions, "ClientError", ClientError, raising=False)
    monkeypatch.setitem(sys.modules, "boto3", boto3)
    monkeypatch.setitem(sys.modules, "botocore", types.ModuleType("botocore"))
    monkeypatch.setitem(sys.modules, "botocore.config", config)
    monkeypatch.setitem(sys.modules, "botocore.exceptions", exceptions)
    spec = importlib.util.spec_from_file_location("settings_publisher", pathlib.Path(__file__).with_name("index.py"))
    assert spec is not None
    assert spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    monkeypatch.setattr(module, "time", clock)
    return module


def run(publisher: types.ModuleType, aliases: list[str] | None = None) -> dict[str, object]:
    """Invoke the handler for the example function.

    Args:
        publisher: The loaded module.
        aliases: Alias names, live alone by default.

    Returns:
        The handler's result.
    """
    event = {"function_name": FUNCTION, "aliases": aliases or ["live"], "health_event": HEALTH_EVENT}
    return publisher.handler(event, None)


def test_a_settings_change_is_published_checked_and_made_live(
    publisher: types.ModuleType, client: FakeLambda, capsys: pytest.CaptureFixture[str]
) -> None:
    """A settings-only apply reaches the alias, pinned to what was read, without logging values."""
    client.change_environment()
    result = run(publisher)
    assert result["status"] == "published"
    assert result["changed_settings"] == ["environment"]
    assert client.aliases["live"]["FunctionVersion"] == "2"
    assert client.called("publish_version") == [
        {"FunctionName": FUNCTION, "CodeSha256": "code-a", "RevisionId": "latest-1"}
    ]
    assert client.called("update_alias")[0]["RevisionId"] == "live-1"
    operations = [name for name, _ in client.calls]
    assert operations.index("invoke") < operations.index("update_alias")
    assert client.called("invoke")[0]["Qualifier"] == "2"
    assert "new-value" not in capsys.readouterr().out + json.dumps(result)


def test_matching_settings_publish_nothing(publisher: types.ModuleType, client: FakeLambda) -> None:
    """An alias already on the current settings is left alone."""
    assert run(publisher)["status"] == "in_sync"
    assert not client.called("publish_version")


def test_an_alias_on_latest_waits_for_the_first_deploy(publisher: types.ModuleType, client: FakeLambda) -> None:
    """The bootstrap package is never published."""
    client.aliases["live"]["FunctionVersion"] = "$LATEST"
    assert run(publisher)["status"] == "awaiting_first_deploy"
    assert not client.called("publish_version")


def test_every_lagging_alias_moves_to_one_version(publisher: types.ModuleType, client: FakeLambda) -> None:
    """Extra aliases follow live onto the same version."""
    client.aliases["orders"] = {"FunctionVersion": "1", "RevisionId": "orders-1"}
    client.change_environment()
    assert run(publisher, ["live", "orders"])["moved_aliases"] == ["live", "orders"]
    assert len(client.called("publish_version")) == 1
    assert client.aliases["orders"]["FunctionVersion"] == "2"


def test_other_code_on_latest_is_never_promoted(publisher: types.ModuleType, client: FakeLambda) -> None:
    """Rolled-back or half-deployed code fails the apply instead of going live."""
    client.change_environment()
    client.configurations["$LATEST"]["CodeSha256"] = "code-b"
    with pytest.raises(publisher.PublishFailedError, match="other code"):
        run(publisher)
    assert not client.called("publish_version")
    assert client.aliases["live"]["FunctionVersion"] == "1"


def test_a_running_deploy_is_waited_out_then_corrected(
    publisher: types.ModuleType, client: FakeLambda, clock: Clock
) -> None:
    """A deploy that published before the settings landed gets a second version with them."""
    client.configurations["2"] = client.configurations["1"] | {"CodeSha256": "code-b"}
    client.configurations["$LATEST"]["CodeSha256"] = "code-b"
    client.change_environment()

    def finish_deploy() -> None:
        """Move the alias to the version the deploy published."""
        client.aliases["live"] = {"FunctionVersion": "2", "RevisionId": "live-2"}

    clock.on_sleep = finish_deploy
    assert run(publisher)["version"] == "3"
    assert client.aliases["live"]["FunctionVersion"] == "3"


def test_a_traffic_shift_is_not_overridden(publisher: types.ModuleType, client: FakeLambda) -> None:
    """An alias carrying canary weights is never moved."""
    client.change_environment()
    client.aliases["live"]["RoutingConfig"] = {"AdditionalVersionWeights": {"2": 0.1}}
    with pytest.raises(publisher.PublishFailedError, match="splitting traffic"):
        run(publisher)
    assert not client.called("update_alias")


@pytest.mark.parametrize(
    ("response", "body"),
    [({"FunctionError": "Unhandled"}, b"{}"), ({}, b'{"statusCode": 500}')],
)
def test_an_unhealthy_version_never_serves(
    publisher: types.ModuleType, client: FakeLambda, response: dict[str, object], body: bytes
) -> None:
    """A version that fails its health check leaves the alias where it was."""
    client.change_environment()
    client.health_response = response
    client.health_body = body
    with pytest.raises(publisher.PublishFailedError, match="health check"):
        run(publisher)
    assert client.aliases["live"]["FunctionVersion"] == "1"


@pytest.mark.parametrize("state", ["Failed", "Pending"])
def test_a_version_that_never_activates_never_serves(
    publisher: types.ModuleType, client: FakeLambda, state: str
) -> None:
    """A failed or stuck initialization leaves the alias where it was."""
    client.change_environment()
    client.new_version_state = state
    with pytest.raises(publisher.PublishFailedError):
        run(publisher)
    assert not client.called("update_alias")


@pytest.mark.parametrize("operation", ["get_function_configuration", "publish_version", "update_alias"])
def test_a_concurrent_change_or_unpropagated_grant_is_retried(
    publisher: types.ModuleType, client: FakeLambda, operation: str
) -> None:
    """Conflicts, failed revision pins and a new role's missing grants are temporary."""
    client.change_environment()
    client.failures[operation] = ["AccessDeniedException", "PreconditionFailedException"]
    assert run(publisher)["status"] == "published"


def test_an_unexpected_error_fails_at_once(publisher: types.ModuleType, client: FakeLambda, clock: Clock) -> None:
    """An error a retry cannot fix is raised without waiting."""
    client.failures["get_alias"] = ["ResourceNotFoundException"]
    with pytest.raises(ClientError):
        run(publisher)
    assert clock.now == 0


def test_an_unreadable_environment_fails_instead_of_comparing_as_empty(
    publisher: types.ModuleType, client: FakeLambda
) -> None:
    """A decryption error is not mistaken for a changed environment."""
    client.configurations["$LATEST"]["Environment"] = {"Error": {"ErrorCode": "AccessDenied"}}
    with pytest.raises(publisher.PublishFailedError, match="environment"):
        run(publisher)
    assert not client.called("publish_version")
