import importlib.util
import pathlib
import sys
import types

import pytest


class ClientError(Exception):
    """Stand-in for botocore's ClientError carrying the same response shape."""

    def __init__(self, code, message=""):
        """Build an error with the given Lambda error code.

        Args:
            code: The AWS error code, such as ResourceConflictException.
            message: The error message.
        """
        super().__init__(code)
        self.response = {"Error": {"Code": code, "Message": message}}


class FakeLambda:
    """In-memory Lambda client holding one function's versions and aliases."""

    def __init__(self, versions, aliases, in_use=()):
        """Seed the fake function.

        Args:
            versions: Published version numbers that exist.
            aliases: Mapping of alias name to (version, routing weights dict).
            in_use: Versions whose deletion Lambda refuses with ResourceConflictException.
        """
        self.versions = [str(v) for v in versions]
        self.aliases = aliases
        self.in_use = {str(v) for v in in_use}
        self.deleted = []

    def get_paginator(self, operation):
        """Return a one-page paginator for list_aliases or list_versions_by_function.

        Args:
            operation: The boto3 operation name.

        Returns:
            An object whose paginate yields a single page.
        """
        client = self

        class Paginator:
            """Single-page paginator."""

            def paginate(self, FunctionName):
                """Yield the one page of results.

                Args:
                    FunctionName: Ignored; the fake holds one function.

                Yields:
                    The page dict boto3 would return.
                """
                if operation == "list_aliases":
                    yield {
                        "Aliases": [
                            {
                                "Name": name,
                                "FunctionVersion": str(version),
                                "RoutingConfig": {"AdditionalVersionWeights": {str(k): w for k, w in weights.items()}},
                            }
                            for name, (version, weights) in client.aliases.items()
                        ]
                    }
                else:
                    yield {"Versions": [{"Version": "$LATEST"}] + [{"Version": v} for v in client.versions]}

        return Paginator()

    def delete_function(self, FunctionName, Qualifier):
        """Delete a version, or refuse when it is in use.

        Args:
            FunctionName: Ignored; the fake holds one function.
            Qualifier: The version to delete.

        Raises:
            ClientError: With ResourceConflictException for a version in use.
        """
        if Qualifier in self.in_use:
            raise ClientError("ResourceConflictException", "in use")
        self.versions.remove(Qualifier)
        self.deleted.append(Qualifier)


@pytest.fixture
def pruner(monkeypatch):
    """Import index.py with boto3 and botocore stubbed out.

    Args:
        monkeypatch: The pytest monkeypatch fixture.

    Returns:
        The imported pruner module.
    """
    boto3 = types.ModuleType("boto3")
    boto3.client = lambda name: None
    botocore = types.ModuleType("botocore")
    exceptions = types.ModuleType("botocore.exceptions")
    exceptions.ClientError = ClientError
    botocore.exceptions = exceptions
    monkeypatch.setitem(sys.modules, "boto3", boto3)
    monkeypatch.setitem(sys.modules, "botocore", botocore)
    monkeypatch.setitem(sys.modules, "botocore.exceptions", exceptions)
    spec = importlib.util.spec_from_file_location("pruner_index", pathlib.Path(__file__).with_name("index.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_keeps_every_aliased_version_and_the_newest_n(pruner):
    """Versions behind live and an extra alias survive, as do the newest three."""
    fake = FakeLambda(range(1, 11), {"live": (9, {}), "stream-a": (2, {})})
    pruner.lambda_client = fake

    result = pruner.prune("fn", 3)

    assert sorted(fake.versions, key=int) == ["2", "8", "9", "10"]
    assert sorted(result["deleted"], key=int) == ["1", "3", "4", "5", "6", "7"]


def test_keeps_a_version_newer_than_every_alias(pruner):
    """A publish whose alias move has not landed yet is never deleted, even with keep 0."""
    fake = FakeLambda([4, 5, 6], {"live": (5, {})})
    pruner.lambda_client = fake

    pruner.prune("fn", 0)

    assert fake.versions == ["5", "6"]


def test_keeps_a_version_with_routing_weight(pruner):
    """A version that only receives weighted traffic counts as aliased."""
    fake = FakeLambda([1, 2, 3, 4, 5], {"live": (5, {3: 0.1})})
    pruner.lambda_client = fake

    pruner.prune("fn", 1)

    assert fake.versions == ["3", "5"]


def test_deletes_nothing_while_aliases_point_at_latest(pruner):
    """Straight after bootstrap every alias is on $LATEST and nothing is pruned."""
    fake = FakeLambda([1, 2], {"live": ("$LATEST", {})})
    pruner.lambda_client = fake

    result = pruner.prune("fn", 0)

    assert fake.versions == ["1", "2"]
    assert result["skipped"] == ["no alias points at a published version"]


def test_a_version_in_use_is_skipped_not_failed(pruner):
    """A conflict from Lambda is recorded as skipped and the run carries on."""
    fake = FakeLambda([1, 2, 3], {"live": (3, {})}, in_use=[1])
    pruner.lambda_client = fake

    result = pruner.prune("fn", 0)

    assert fake.versions == ["1", "3"]
    assert result["errors"] == []
    assert result["skipped"] == ["1: in use"]


def test_handler_reads_keep_versions_from_the_event_or_environment(pruner, monkeypatch):
    """The event's keep_versions wins; PRUNE_KEEP_VERSIONS is the fallback."""
    fake = FakeLambda(range(1, 7), {"live": (6, {})})
    pruner.lambda_client = fake
    monkeypatch.setenv("PRUNE_FUNCTION_NAMES", "fn")
    monkeypatch.setenv("PRUNE_KEEP_VERSIONS", "4")

    pruner.handler({}, None)
    assert fake.versions == ["3", "4", "5", "6"]

    pruner.handler({"function_names": ["fn"], "keep_versions": 2}, None)
    assert fake.versions == ["5", "6"]
