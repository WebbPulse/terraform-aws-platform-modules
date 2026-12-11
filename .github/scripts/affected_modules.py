"""Decide which modules a diff affects, and which directories CI therefore runs.

A module is an immediate subdirectory of `modules/`. Every changed path is
attributed to the modules it can reach: a file under `modules/<name>/` belongs to
that module, a file under `examples/<name>-<variant>/` belongs to the module its
directory name is prefixed with, and anything that can move every module at once
belongs to all of them. A module another module reads through a relative
`source` path, whether from its own `.tf` files, a test fixture or a
`.tftest.hcl` run block, also drags in its dependents, so a change to a shared
module still runs every suite that embeds it.

The resulting module set drives three matrices: the directories to validate
(each affected module plus its own examples and every example sourcing an
affected module, minus the ones needing a caller supplied provider alias), the
modules to test, and whether the node and python suites have to run. A base that
cannot be resolved is reported as unknown, which yields every module.
"""

import argparse
import contextlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

VALIDATE_SKIP = ("modules/acm-certificate", "modules/ses-mail-domain", "modules/staging-dns")
"""Directories that cannot validate standalone; they need a caller supplied alias."""

FULL_PATHS = (
    ".github/workflows/terraform-ci.yml",
    ".github/scripts/affected_modules.py",
    ".github/scripts/test_affected_modules.py",
    ".github/scripts/local_module_override.py",
)
"""Files whose change can alter how every module is built, tested or validated."""

NODE_MODULE = "staging-access-gate"
"""The one module carrying a node suite alongside its terraform tests."""

PYTHON_MODULE = "ses-forwarder"
"""The one module carrying a pytest suite alongside its terraform tests."""

RELATIVE_SOURCE_RE = re.compile(r'^\s*source\s*=\s*"(\.{1,2}/[^"]*)"\s*$')
"""A module block pointing at a local directory rather than the registry."""

MIN_FILE_PARTS = 3
"""Path segments in `<top>/<name>/<file>`, the shortest path inside a module or example."""

Attribution = dict[str, tuple[str, set[str]]]
"""Each changed path mapped to its attribution label and the modules it reaches."""


class UnknownDiffError(Exception):
    """The diff could not be computed, so every module has to be assumed affected."""


class Selection(NamedTuple):
    """The directories and suites CI runs for an affected set."""

    validate: list[str]
    """Directories to `terraform validate`."""
    tests: list[str]
    """Module directories to `terraform test`."""
    node: bool
    """Whether the node suite runs."""
    python: bool
    """Whether the python suite runs."""


class Resolution(NamedTuple):
    """The affected modules for a diff and why."""

    affected: set[str]
    """Affected module names, dependents included."""
    all_flag: bool
    """Whether every module is affected."""
    attribution: Attribution
    """Each changed path mapped to the modules it directly affects."""
    reason: str
    """A one-line verdict for the log and the step summary."""


def _run(args: list[str], cwd: Path) -> str:
    """Run a git command and return its stdout.

    Args:
        args: The command and its arguments.
        cwd: The directory to run it in.

    Returns:
        The command's standard output.

    Raises:
        UnknownDiffError: The command could not start or exited non-zero.
    """
    command = " ".join(args)
    try:
        done = subprocess.run(args, cwd=cwd, capture_output=True, text=True, check=False)  # noqa: S603
    except OSError as error:
        message = f"could not run {command}: {error}"
        raise UnknownDiffError(message) from error
    if done.returncode != 0:
        message = f"{command} failed: {done.stderr.strip() or done.stdout.strip()}"
        raise UnknownDiffError(message)
    return done.stdout


def _have(ref: str, repo_root: Path) -> bool:
    """Whether the ref resolves to an object already present locally."""
    try:
        _run(["git", "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"], repo_root)
    except UnknownDiffError:
        return False
    return True


def changed_paths(base: str, head: str, repo_root: Path) -> list[str]:
    """Repo-relative paths changed between base and head, with a fetch if needed.

    Raises `UnknownDiffError` when base is empty, is the all-zero sha a first push carries,
    cannot be resolved even after fetching, or is not an ancestor of head, since a
    diff against an unrelated commit would silently under-report.
    """
    if not base:
        message = "base is empty, so the diff is unknown"
        raise UnknownDiffError(message)
    if set(base) == {"0"}:
        message = "base is the zero sha, so the diff is unknown"
        raise UnknownDiffError(message)

    if not _have(base, repo_root):
        with contextlib.suppress(UnknownDiffError):
            _run(["git", "fetch", "--no-tags", "--depth=1", "origin", base], repo_root)
    if not _have(base, repo_root):
        message = f"base {base} could not be resolved, even after a fetch"
        raise UnknownDiffError(message)
    if not _have(head, repo_root):
        message = f"head {head} could not be resolved"
        raise UnknownDiffError(message)

    try:
        _run(["git", "merge-base", "--is-ancestor", base, head], repo_root)
    except UnknownDiffError as error:
        message = f"base {base} is not an ancestor of {head}"
        raise UnknownDiffError(message) from error

    output = _run(["git", "diff", "--name-only", base, head], repo_root)
    return [line for line in output.splitlines() if line.strip()]


def discover_modules(repo_root: Path) -> list[str]:
    """Module names: immediate subdirectories of `modules/`."""
    modules_dir = repo_root / "modules"
    if not modules_dir.is_dir():
        return []
    return sorted(
        path.name
        for path in modules_dir.iterdir()
        if path.is_dir() and not path.name.startswith(".")
    )


def discover_examples(repo_root: Path) -> list[str]:
    """Example names: immediate subdirectories of `examples/`."""
    examples_dir = repo_root / "examples"
    if not examples_dir.is_dir():
        return []
    return sorted(
        path.name
        for path in examples_dir.iterdir()
        if path.is_dir() and not path.name.startswith(".")
    )


def example_owner(example: str, modules: list[str]) -> str | None:
    """The module an example belongs to: the longest module name it is prefixed with.

    `lambda-function-image` belongs to `lambda-function`, never to a shorter name
    that happens to also be a prefix, so the longest match is the only safe read.
    """
    owners = [module for module in modules if example == module or example.startswith(module + "-")]
    return max(owners, key=len, default=None)


def relative_sources(path: Path, anchor: Path) -> list[Path]:
    """Resolve every relative module `source` in one Terraform file.

    Args:
        path: The `.tf` or `.tftest.hcl` file to read.
        anchor: The directory its relative sources resolve against: the file's
            own directory for `.tf`, the module root for `.tftest.hcl`, since
            `terraform test` runs from there.

    Returns:
        The resolved target directories, in file order; empty when the file
        cannot be read.
    """
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        return []
    targets: list[Path] = []
    for line in text.splitlines():
        match = RELATIVE_SOURCE_RE.match(line)
        if match:
            targets.append((anchor / match.group(1)).resolve())
    return targets


def referenced_modules(root: Path, modules_dir: Path, modules: list[str]) -> set[str]:
    """Name the modules a directory tree reads through relative sources.

    Args:
        root: A module or example directory; its `.tf` files and `.tftest.hcl`
            suites are scanned recursively, `.terraform` caches excepted.
        modules_dir: The repository's `modules/` directory.
        modules: The known module names.

    Returns:
        Every known module some file under root sources, which can include the
        module root itself when a test fixture points back at it.
    """
    resolved_modules_dir = modules_dir.resolve()
    known = set(modules)
    found: set[str] = set()
    files = [(path, path.parent) for path in sorted(root.rglob("*.tf"))]
    files += [(path, root) for path in sorted(root.rglob("*.tftest.hcl"))]
    for path, anchor in files:
        if ".terraform" in path.relative_to(root).parts:
            continue
        for target in relative_sources(path, anchor):
            try:
                parts = target.relative_to(resolved_modules_dir).parts
            except ValueError:
                continue
            if len(parts) == 1 and parts[0] in known:
                found.add(parts[0])
    return found


def build_dependents(repo_root: Path, modules: list[str]) -> dict[str, set[str]]:
    """Map each module to the modules that read it through a relative source.

    A module reads another when its own code, a test fixture, or a
    `.tftest.hcl` run block sources it. The map is transitive, so changing a
    module deep in a chain still reaches everyone above it.

    Args:
        repo_root: The repository root.
        modules: The known module names.

    Returns:
        Each module mapped to its dependents, never including itself.
    """
    modules_dir = repo_root / "modules"
    direct: dict[str, set[str]] = {module: set() for module in modules}
    for module in modules:
        for target in referenced_modules(modules_dir / module, modules_dir, modules):
            if target != module:
                direct[target].add(module)

    dependents: dict[str, set[str]] = {}
    for module in modules:
        seen: set[str] = set()
        stack = list(direct[module])
        while stack:
            current = stack.pop()
            if current in seen:
                continue
            seen.add(current)
            stack.extend(direct.get(current, ()))
        seen.discard(module)
        dependents[module] = seen
    return dependents


def build_example_sources(
    repo_root: Path, modules: list[str], examples: list[str]
) -> dict[str, set[str]]:
    """Map each example to the modules it sources.

    Args:
        repo_root: The repository root.
        modules: The known module names.
        examples: The known example names.

    Returns:
        Each example mapped to every module its configuration sources locally.
    """
    modules_dir = repo_root / "modules"
    examples_dir = repo_root / "examples"
    return {
        example: referenced_modules(examples_dir / example, modules_dir, modules)
        for example in examples
    }


def attribute(
    paths: list[str], modules: list[str], examples: list[str]
) -> tuple[Attribution, bool]:
    """Map each changed path to the modules it directly affects, before dependents.

    Returns the per-path attribution and whether every module is forced.
    """
    all_modules = set(modules)
    attribution: Attribution = {}
    forced = False

    for path in paths:
        if path in FULL_PATHS:
            attribution[path] = ("workflow", set(all_modules))
            forced = True
            continue

        parts = path.split("/")

        if parts[0] == "modules":
            if len(parts) >= MIN_FILE_PARTS and parts[1] in all_modules:
                attribution[path] = ("module", {parts[1]})
            else:
                attribution[path] = ("modules-root", set(all_modules))
                forced = True
            continue

        if parts[0] == "examples":
            if len(parts) >= MIN_FILE_PARTS and parts[1] in examples:
                owner = example_owner(parts[1], modules)
                if owner is None:
                    attribution[path] = ("example-unowned", set(all_modules))
                    forced = True
                else:
                    attribution[path] = ("example", {owner})
            else:
                attribution[path] = ("examples-root", set(all_modules))
                forced = True
            continue

        attribution[path] = ("outside", set(all_modules))
        forced = True

    return attribution, forced


def select_directories(
    affected: set[str],
    modules: list[str],
    examples: list[str],
    repo_root: Path,
    example_sources: dict[str, set[str]],
) -> Selection:
    """Pick the directories and suites CI runs for an affected set.

    A module is validated and tested when it is affected; an example is validated
    when its owning module is, or when any module it sources is. The skip list
    drops the directories that cannot stand alone, and only a module holding a
    `tests` directory can be tested.

    Args:
        affected: The affected module names, dependents included.
        modules: The known module names.
        examples: The known example names.
        repo_root: The repository root.
        example_sources: Each example mapped to the modules it sources.

    Returns:
        The validate directories, the test directories, the node flag and the
        python flag, which also unpacks as a tuple in that order.
    """
    validate = []
    for module in modules:
        if module not in affected:
            continue
        directory = f"modules/{module}"
        if directory not in VALIDATE_SKIP:
            validate.append(directory)
    for example in examples:
        owner = example_owner(example, modules)
        sources_affected = bool(example_sources.get(example, set()) & affected)
        if owner is None or owner in affected or sources_affected:
            directory = f"examples/{example}"
            if directory not in VALIDATE_SKIP:
                validate.append(directory)

    tests = [
        f"modules/{module}"
        for module in modules
        if module in affected and (repo_root / "modules" / module / "tests").is_dir()
    ]

    return Selection(
        validate=validate,
        tests=tests,
        node=NODE_MODULE in affected,
        python=PYTHON_MODULE in affected,
    )


def untested_modules(repo_root: Path, modules: list[str]) -> list[str]:
    """Modules shipping no `tests` directory, which the workflow treats as an error."""
    return [module for module in modules if not (repo_root / "modules" / module / "tests").is_dir()]


def render_summary(resolution: Resolution, affected: list[str], selection: Selection) -> str:
    """Render the `$GITHUB_STEP_SUMMARY` markdown: the verdict, then path to modules.

    Args:
        resolution: The affected set, its attribution and the verdict.
        affected: The affected module names, in module order.
        selection: The directories and suites CI runs.

    Returns:
        The summary markdown.
    """
    lines = ["## Affected modules", "", resolution.reason, ""]
    lines.append("| Field | Value |")
    lines.append("| --- | --- |")
    lines.append(f"| modules | `{json.dumps(affected)}` |")
    lines.append(f"| all | `{str(resolution.all_flag).lower()}` |")
    lines.append(f"| validate | {len(selection.validate)} directories |")
    lines.append(f"| test | {len(selection.tests)} modules |")
    lines.append(f"| node | `{str(selection.node).lower()}` |")
    lines.append(f"| python | `{str(selection.python).lower()}` |")
    lines.append("")

    attribution = resolution.attribution
    if attribution:
        lines.append("| Changed path | Modules |")
        lines.append("| --- | --- |")
        for path in sorted(attribution):
            label, owners = attribution[path]
            rendered = ", ".join(f"`{name}`" for name in sorted(owners)) if owners else "_none_"
            lines.append(f"| `{path}` | {rendered} <sub>{label}</sub> |")
    else:
        lines.append("No changed paths were attributed.")
    lines.append("")
    return "\n".join(lines)


def write_outputs(values: dict[str, str], summary: str) -> None:
    """Write the job outputs and append the step summary, when running under Actions.

    Args:
        values: The job outputs, written as `key=value` lines.
        summary: The step summary markdown.
    """
    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path:
        with Path(output_path).open("a", encoding="utf-8") as handle:
            handle.writelines(f"{key}={value}\n" for key, value in values.items())

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with Path(summary_path).open("a", encoding="utf-8") as handle:
            handle.write(summary + "\n")


def describe(paths: list[str], modules: list[str], affected: set[str], *, all_flag: bool) -> str:
    """Write the one-line verdict for a diff that resolved.

    Args:
        paths: The changed paths.
        modules: The known module names.
        affected: The affected module names, dependents included.
        all_flag: Whether every module is affected.

    Returns:
        The verdict.
    """
    if not paths:
        return "No files changed, so no module is affected."
    if all_flag:
        return f"All {len(modules)} modules are affected by {len(paths)} changed file(s)."
    if affected:
        return (
            f"{len(affected)} of {len(modules)} modules affected by "
            f"{len(paths)} changed file(s): {', '.join(sorted(affected))}."
        )
    return f"No module is affected by the {len(paths)} changed file(s)."


def resolve(
    diff: tuple[str, str], repo_root: Path, modules: list[str], examples: list[str]
) -> Resolution:
    """Work out the affected modules for a diff, dependents included.

    Args:
        diff: The base and head refs.
        repo_root: The repository root.
        modules: The known module names.
        examples: The known example names.

    Returns:
        The affected set, whether it is every module, the per-path attribution and
        the verdict. A diff that cannot be computed affects every module.
    """
    base, head = diff
    try:
        paths = changed_paths(base, head, repo_root)
    except UnknownDiffError as error:
        return Resolution(
            affected=set(modules),
            all_flag=True,
            attribution={},
            reason=f"All {len(modules)} modules: {error}.",
        )
    if not modules:
        return Resolution(
            affected=set(),
            all_flag=False,
            attribution={},
            reason="No modules found under modules/.",
        )

    attribution, forced = attribute(paths, modules, examples)
    direct: set[str] = set()
    for _label, owners in attribution.values():
        direct |= owners

    dependents = build_dependents(repo_root, modules)
    affected = set(direct)
    for module in direct:
        affected |= dependents.get(module, set())

    all_flag = forced or (bool(modules) and affected == set(modules))
    reason = describe(paths, modules, affected, all_flag=all_flag)
    return Resolution(affected=affected, all_flag=all_flag, attribution=attribution, reason=reason)


def main(argv: list[str] | None = None) -> int:
    """Resolve the affected modules and emit the resolve job's outputs.

    Args:
        argv: The command line arguments; `sys.argv` when omitted.

    Returns:
        The exit code: 1 when a module ships no tests, otherwise 0.
    """
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--repo-root", default=".")
    args = parser.parse_args(argv)

    repo_root = Path(args.repo_root).resolve()
    modules = discover_modules(repo_root)
    examples = discover_examples(repo_root)

    missing = untested_modules(repo_root, modules)
    for module in missing:
        print(
            f"::error::modules/{module} has no tests directory; "
            "every module must ship a .tftest.hcl suite"
        )
    if missing:
        return 1

    resolution = resolve((args.base, args.head), repo_root, modules, examples)
    affected = [module for module in modules if module in resolution.affected]
    example_sources = build_example_sources(repo_root, modules, examples)
    selection = select_directories(
        resolution.affected, modules, examples, repo_root, example_sources
    )

    values = {
        "modules": json.dumps(affected),
        "all": str(bool(resolution.all_flag)).lower(),
        "any": str(bool(affected)).lower(),
        "validate": json.dumps(selection.validate),
        "test": json.dumps(selection.tests),
        "node": str(bool(selection.node)).lower(),
        "python": str(bool(selection.python)).lower(),
        "reason": resolution.reason,
    }

    write_outputs(values, render_summary(resolution, affected, selection))

    print(resolution.reason)
    print(f"modules={values['modules']}")
    print(
        f"all={values['all']} any={values['any']} node={values['node']} python={values['python']}"
    )
    print(f"validate: {len(selection.validate)} directories")
    print(f"test: {len(selection.tests)} modules")
    return 0


if __name__ == "__main__":
    sys.exit(main())
