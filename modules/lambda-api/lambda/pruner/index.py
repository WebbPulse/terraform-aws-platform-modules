import json
import os

import boto3
from botocore.exceptions import ClientError

lambda_client = boto3.client("lambda")


def alias_versions(function_name):
    """Collect every version an alias of the function points at or routes weight to.

    Args:
        function_name: Name of the Lambda function whose aliases are listed.

    Returns:
        A set of version strings referenced by any alias, including versions that only
        receive weighted traffic through a routing config.

    Raises:
        botocore.exceptions.ClientError: If ListAliases fails.
    """
    versions = set()
    paginator = lambda_client.get_paginator("list_aliases")
    for page in paginator.paginate(FunctionName=function_name):
        for alias in page["Aliases"]:
            versions.add(alias["FunctionVersion"])
            weights = (alias.get("RoutingConfig") or {}).get("AdditionalVersionWeights") or {}
            versions.update(weights.keys())
    return versions


def published_versions(function_name):
    """List the numbered published versions of a function, leaving out $LATEST.

    Args:
        function_name: Name of the Lambda function whose versions are listed.

    Returns:
        A list of version strings such as "1" and "2", in the order Lambda returns them.

    Raises:
        botocore.exceptions.ClientError: If ListVersionsByFunction fails.
    """
    versions = []
    paginator = lambda_client.get_paginator("list_versions_by_function")
    for page in paginator.paginate(FunctionName=function_name):
        for version in page["Versions"]:
            if version["Version"].isdigit():
                versions.append(version["Version"])
    return versions


def prune(function_name):
    """Delete every published version older than the newest aliased one and not aliased itself.

    A version newer than the newest aliased version is kept, because it is a publish whose
    alias update has not landed yet. A version Lambda refuses to delete because it is in use
    is recorded as skipped, and one that is already gone is ignored.

    Args:
        function_name: Name of the Lambda function to prune.

    Returns:
        A dict with the function name and the kept, deleted, skipped and errors lists.

    Raises:
        botocore.exceptions.ClientError: If listing the aliases or versions fails.
    """
    result = {"function": function_name, "kept": [], "deleted": [], "skipped": [], "errors": []}

    keep = alias_versions(function_name)
    numbered = [int(v) for v in keep if v.isdigit()]
    result["kept"] = sorted(keep)
    if not numbered:
        result["skipped"].append("no alias points at a published version")
        return result

    newest_aliased = max(numbered)
    for version in published_versions(function_name):
        if version in keep or int(version) >= newest_aliased:
            continue
        try:
            lambda_client.delete_function(FunctionName=function_name, Qualifier=version)
            result["deleted"].append(version)
        except ClientError as error:
            code = error.response["Error"]["Code"]
            if code == "ResourceNotFoundException":
                continue
            if code == "ResourceConflictException":
                result["skipped"].append(f"{version}: {error.response['Error'].get('Message', code)}")
                continue
            result["errors"].append(f"{version}: {code}")
    return result


def handler(event, context):
    """Prune each named function and log one JSON summary line.

    Args:
        event: The invocation payload. Its function_names list names the functions to prune;
            when absent, the comma separated PRUNE_FUNCTION_NAMES environment variable does.
        context: The Lambda context object, unused.

    Returns:
        A dict whose results list holds one prune summary per function. A function whose
        listing failed carries the error code in its errors list instead of raising, so an
        apply-time invocation never fails the apply.
    """
    names = (event or {}).get("function_names") or [
        name for name in os.environ.get("PRUNE_FUNCTION_NAMES", "").split(",") if name
    ]

    results = []
    for name in names:
        try:
            results.append(prune(name))
        except ClientError as error:
            results.append({"function": name, "errors": [error.response["Error"]["Code"]]})

    failed = any(r.get("errors") for r in results)
    print(json.dumps({"level": "ERROR" if failed else "INFO", "event": "lambda_version_prune", "results": results}))
    return {"results": results}
