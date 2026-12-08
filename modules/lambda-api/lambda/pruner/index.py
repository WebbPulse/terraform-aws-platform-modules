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


def prune(function_name, keep_versions):
    """Delete every published version no alias points at, apart from the newest few.

    Kept are: every version an alias points at or routes weight to; every version newer than
    the newest aliased one, because it is a publish whose alias move has not landed yet; and
    the newest keep_versions published versions, for rollback. A version Lambda refuses to
    delete because it is in use is recorded as skipped, and one that is already gone is ignored.

    Args:
        function_name: Name of the Lambda function to prune.
        keep_versions: How many of the newest published versions to keep regardless of aliases.

    Returns:
        A dict with the function name and the kept, deleted, skipped and errors lists.

    Raises:
        botocore.exceptions.ClientError: If listing the aliases or versions fails.
    """
    result = {"function": function_name, "kept": [], "deleted": [], "skipped": [], "errors": []}

    aliased = alias_versions(function_name)
    numbered = [int(v) for v in aliased if v.isdigit()]
    if not numbered:
        result["kept"] = sorted(aliased)
        result["skipped"].append("no alias points at a published version")
        return result

    newest_aliased = max(numbered)
    published = sorted((int(v) for v in published_versions(function_name)), reverse=True)
    newest = set(published[:keep_versions]) if keep_versions > 0 else set()

    for number in sorted(published):
        version = str(number)
        if version in aliased or number > newest_aliased or number in newest:
            result["kept"].append(version)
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
        event: The invocation payload. Its function_names list names the functions to prune and
            its keep_versions sets how many newest versions to keep; when absent, the comma
            separated PRUNE_FUNCTION_NAMES and the PRUNE_KEEP_VERSIONS environment variables do.
        context: The Lambda context object, unused.

    Returns:
        A dict whose results list holds one prune summary per function. A function whose
        listing failed carries the error code in its errors list instead of raising, so an
        apply-time invocation never fails the apply.
    """
    names = (event or {}).get("function_names") or [
        name for name in os.environ.get("PRUNE_FUNCTION_NAMES", "").split(",") if name
    ]

    keep = (event or {}).get("keep_versions")
    if keep is None:
        keep = int(os.environ.get("PRUNE_KEEP_VERSIONS", "3"))

    results = []
    for name in names:
        try:
            results.append(prune(name, int(keep)))
        except ClientError as error:
            results.append({"function": name, "errors": [error.response["Error"]["Code"]]})

    failed = any(r.get("errors") for r in results)
    print(json.dumps({"level": "ERROR" if failed else "INFO", "event": "lambda_version_prune", "results": results}))
    return {"results": results}
