import json
import time
from typing import NotRequired, TypedDict

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

READY_SECONDS = 300
ACTIVE_SECONDS = 300
POLL_SECONDS = 5

RETRYABLE_CODES = frozenset(
    {
        "AccessDeniedException",
        "PreconditionFailedException",
        "ResourceConflictException",
        "TooManyRequestsException",
    }
)

lambda_client = boto3.client("lambda", config=Config(read_timeout=120))


class EnvironmentSettings(TypedDict, total=False):
    """The environment block of a function configuration."""

    Variables: dict[str, str]
    Error: dict[str, str]


class LayerSettings(TypedDict):
    """One layer of a function configuration."""

    Arn: str


class VpcSettings(TypedDict, total=False):
    """The VPC block of a function configuration."""

    SubnetIds: list[str]
    SecurityGroupIds: list[str]


class FunctionConfiguration(TypedDict, total=False):
    """The fields this function reads from a GetFunctionConfiguration response."""

    FunctionName: str
    Architectures: list[str]
    CodeSha256: str
    Environment: EnvironmentSettings
    EphemeralStorage: dict[str, int]
    Handler: str
    LastUpdateStatus: str
    Layers: list[LayerSettings]
    LoggingConfig: dict[str, str]
    MemorySize: int
    RevisionId: str
    Role: str
    Runtime: str
    SnapStart: dict[str, str]
    State: str
    Timeout: int
    TracingConfig: dict[str, str]
    VpcConfig: VpcSettings


class LaggingAlias(TypedDict):
    """An alias to move, with the revision it was read at."""

    name: str
    revision: str


class PublishRequest(TypedDict):
    """The invocation payload for one function."""

    function_name: str
    aliases: list[str]
    health_event: NotRequired[str | None]


class PublishResult(TypedDict):
    """What one invocation did, naming changed settings but never their values."""

    function: str
    status: str
    version: str | None
    moved_aliases: list[str]
    changed_settings: list[str]


class NotReadyError(Exception):
    """The function cannot be published yet, because a deploy or canary is still in progress."""


class PublishFailedError(Exception):
    """The new version must not serve, or could not be published in time."""


def versioned_settings(configuration: FunctionConfiguration) -> dict[str, object]:
    """Pick the settings a published version freezes out of a function configuration.

    Args:
        configuration: A GetFunctionConfiguration response.

    Returns:
        Setting name to a normalized value, comparable between $LATEST and a published version.

    Raises:
        PublishFailedError: If Lambda could not decrypt the environment, which would otherwise
            compare as an empty one.
    """
    environment = configuration.get("Environment") or {}
    if environment.get("Error"):
        raise PublishFailedError(f"{configuration.get('FunctionName')}: Lambda could not read its environment")
    vpc = configuration.get("VpcConfig") or {}
    return {
        "architectures": configuration.get("Architectures"),
        "environment": environment.get("Variables") or {},
        "ephemeral_storage": (configuration.get("EphemeralStorage") or {}).get("Size"),
        "handler": configuration.get("Handler"),
        "layers": [layer["Arn"] for layer in configuration.get("Layers") or []],
        "logging": configuration.get("LoggingConfig") or {},
        "memory_size": configuration.get("MemorySize"),
        "role": configuration.get("Role"),
        "runtime": configuration.get("Runtime"),
        "snapstart": (configuration.get("SnapStart") or {}).get("ApplyOn", "None"),
        "timeout": configuration.get("Timeout"),
        "tracing": (configuration.get("TracingConfig") or {}).get("Mode"),
        "vpc": [sorted(vpc.get("SubnetIds") or []), sorted(vpc.get("SecurityGroupIds") or [])],
    }


def wait_until_active(function_name: str, version: str) -> None:
    """Wait for a published version to accept invocations.

    Args:
        function_name: Name of the function.
        version: The published version number.

    Raises:
        PublishFailedError: If the version fails to initialize or is not active in time.
    """
    deadline = time.monotonic() + ACTIVE_SECONDS
    while True:
        state = lambda_client.get_function_configuration(FunctionName=function_name, Qualifier=version).get("State")
        if state == "Failed":
            raise PublishFailedError(f"{function_name}: version {version} failed to initialize")
        if state != "Pending":
            return
        if time.monotonic() >= deadline:
            raise PublishFailedError(f"{function_name}: version {version} is still pending")
        time.sleep(POLL_SECONDS)


def check_health(function_name: str, version: str, health_event: str) -> None:
    """Invoke a version that no alias serves yet and require a healthy answer.

    Args:
        function_name: Name of the function.
        version: The published version number.
        health_event: The JSON event to send.

    Raises:
        PublishFailedError: If the invocation errors or answers an HTTP status of 400 or more.
    """
    response = lambda_client.invoke(FunctionName=function_name, Qualifier=version, Payload=health_event.encode())
    if response.get("FunctionError"):
        raise PublishFailedError(f"{function_name}: version {version} failed its health check")
    body = json.loads(response["Payload"].read() or b"null")
    status = body.get("statusCode") if isinstance(body, dict) else None
    if status is not None and int(status) >= 400:
        raise PublishFailedError(f"{function_name}: version {version} answered its health check with {status}")


def publish_settings(function_name: str, aliases: list[str], health_event: str | None) -> PublishResult:
    """Publish $LATEST and move the aliases to it when only its settings are ahead of them.

    Args:
        function_name: Name of the function.
        aliases: Names of the aliases that serve it.
        health_event: JSON event the new version must answer before an alias moves, or None.

    Returns:
        The result, whose status is published, in_sync, or awaiting_first_deploy.

    Raises:
        NotReadyError: If $LATEST holds other code than an alias serves, an alias splits traffic,
            or an update is still running.
        PublishFailedError: If the new version is unhealthy.
        botocore.exceptions.ClientError: If a Lambda call fails.
    """
    latest: FunctionConfiguration = lambda_client.get_function_configuration(FunctionName=function_name)
    if latest.get("LastUpdateStatus") == "InProgress":
        raise NotReadyError(f"{function_name}: an update is still in progress")
    wanted = versioned_settings(latest)

    published = 0
    changed: set[str] = set()
    lagging: list[LaggingAlias] = []
    for name in aliases:
        alias = lambda_client.get_alias(FunctionName=function_name, Name=name)
        if (alias.get("RoutingConfig") or {}).get("AdditionalVersionWeights"):
            raise NotReadyError(f"{function_name}: alias {name} is splitting traffic between versions")
        if alias["FunctionVersion"] == "$LATEST":
            continue
        published += 1
        serving: FunctionConfiguration = lambda_client.get_function_configuration(
            FunctionName=function_name, Qualifier=alias["FunctionVersion"]
        )
        if serving["CodeSha256"] != latest["CodeSha256"]:
            raise NotReadyError(
                f"{function_name}: alias {name} serves other code than $LATEST, so a deploy is unfinished or was rolled back"
            )
        current = versioned_settings(serving)
        differing = {field for field, value in wanted.items() if current[field] != value}
        if differing:
            changed |= differing
            lagging.append({"name": name, "revision": alias["RevisionId"]})

    result: PublishResult = {
        "function": function_name,
        "status": "in_sync" if published else "awaiting_first_deploy",
        "version": None,
        "moved_aliases": [],
        "changed_settings": sorted(changed),
    }
    if not lagging:
        return result

    version = lambda_client.publish_version(
        FunctionName=function_name, CodeSha256=latest["CodeSha256"], RevisionId=latest["RevisionId"]
    )["Version"]
    wait_until_active(function_name, version)
    if health_event:
        check_health(function_name, version, health_event)
    for alias in lagging:
        lambda_client.update_alias(
            FunctionName=function_name, Name=alias["name"], FunctionVersion=version, RevisionId=alias["revision"]
        )
        result["moved_aliases"].append(alias["name"])
    result["status"] = "published"
    result["version"] = version
    return result


def handler(event: PublishRequest, context: object) -> PublishResult:
    """Bring one function's aliases onto its current settings, waiting out a running deploy.

    Args:
        event: The function, its aliases and an optional health event.
        context: The Lambda context object, unused.

    Returns:
        The publish result, also logged as one JSON line.

    Raises:
        PublishFailedError: If the aliases could not be moved, which fails the Terraform apply so
            the next apply tries again.
        botocore.exceptions.ClientError: If a Lambda call fails for a reason a retry cannot fix.
    """
    function_name = event["function_name"]
    deadline = time.monotonic() + READY_SECONDS
    while True:
        try:
            result = publish_settings(function_name, event["aliases"], event.get("health_event"))
            print(json.dumps({"level": "INFO", "event": "lambda_settings_publish", **result}))
            return result
        except NotReadyError as error:
            reason = str(error)
        except ClientError as error:
            code = error.response["Error"]["Code"]
            if code not in RETRYABLE_CODES:
                raise
            reason = f"{function_name}: {code}"
        if time.monotonic() >= deadline:
            print(json.dumps({"level": "ERROR", "event": "lambda_settings_publish", "reason": reason}))
            raise PublishFailedError(f"{reason}. The new settings are not live; finish the deploy, then apply again.")
        time.sleep(POLL_SECONDS)
