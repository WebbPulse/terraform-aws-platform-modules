"""Pauses signed downloads from one S3 bucket when too much is read from it.

Reads are counted from the log files of a CloudTrail trail that records only this bucket's downloads.
"""

import gzip
import json
import os
from collections.abc import Callable, Iterable, Mapping
from dataclasses import asdict, dataclass, field, replace
from datetime import UTC, datetime, timedelta
from typing import Any, Literal, Protocol

MINUTE = timedelta(minutes=1)
SHORT_WINDOW = timedelta(minutes=5)
LATE_FILES = timedelta(hours=1)
DAY = timedelta(days=1)
PROBE_AFTER = timedelta(minutes=30)
BLIND_AFTER = timedelta(hours=1)
WARNING_SHARE = 0.5

Outcome = Literal["open", "tripped", "paused", "reopening", "reopened"]
Points = dict[datetime, float]


class Api(Protocol):
    """The AWS calls the cut-off makes."""

    def read_state(self) -> str:
        """Return the stored state document."""
        ...

    def write_state(self, document: str) -> None:
        """Replace the stored state document."""
        ...

    def read_tally(self) -> str | None:
        """Return the stored tally, or None when there is none."""
        ...

    def write_tally(self, document: str) -> None:
        """Replace the stored tally."""
        ...

    def log_files(self, after: datetime) -> list[str]:
        """Return the keys of the trail's log files named for this time or later, oldest first."""
        ...

    def log_file(self, key: str) -> bytes:
        """Return one compressed log file."""
        ...

    def recording(self) -> bool:
        """Return whether the trail is recording."""
        ...

    def start_recording(self) -> None:
        """Start the trail."""
        ...

    def stop_recording(self) -> None:
        """Stop the trail, which also stops its charges."""
        ...

    def blocked_roles(self) -> set[str]:
        """Return the names of every role the deny policy is attached to."""
        ...

    def block(self, role: str) -> None:
        """Attach the deny policy to a role."""
        ...

    def unblock(self, role: str) -> None:
        """Detach the deny policy from a role, accepting that it is already gone."""
        ...

    def publish(self, subject: str, message: str) -> None:
        """Send an alert."""
        ...

    def probe(self) -> None:
        """Download the test object."""
        ...


@dataclass(frozen=True)
class Config:
    """What one cut-off watches and the limits it holds.

    Attributes:
        name: Function name, used in alerts.
        bucket: Bucket whose signed downloads are paused.
        logs_bucket: Bucket that holds the trail's log files.
        roles: Names of every role that can read the bucket.
        reopen_generation: Number a reviewed change raises to reopen downloads.
        limits: Most bytes and requests allowed in each window.
    """

    name: str
    bucket: str
    logs_bucket: str
    roles: frozenset[str]
    reopen_generation: int
    limits: Mapping[str, float]


@dataclass(frozen=True)
class State:
    """What the cut-off remembers between runs.

    Attributes:
        tripped: Whether downloads are paused.
        generation: Last reopen generation acted on.
        counting_since: When counting last started, as an ISO time.
        warned_at: When the last warning was sent, as an ISO time.
    """

    tripped: bool
    generation: int
    counting_since: str | None = None
    warned_at: str | None = None


@dataclass(frozen=True)
class Download:
    """One recorded read.

    Attributes:
        at: When it was made.
        size: Bytes sent, or None when a successful read does not say.
        signed: Whether it may have used a signed link.
    """

    at: datetime
    size: float | None
    signed: bool


@dataclass
class Tally:
    """What has been counted so far.

    Attributes:
        read_until: When the log files were last listed.
        files: Log files already counted that a later listing may return again.
        sizes: Bytes sent through signed links, by minute.
        requests: Recorded reads of every kind, refused ones included, by minute.
        last_event: Time of the newest read counted.
    """

    read_until: datetime
    files: set[str] = field(default_factory=set)
    sizes: Points = field(default_factory=dict)
    requests: Points = field(default_factory=dict)
    last_event: datetime | None = None


class CutoffError(RuntimeError):
    """The cut-off cannot do its job and a person has to look."""


def parse_state(document: str) -> State:
    """Read a stored state document.

    Args:
        document: JSON as stored.

    Returns:
        The state.

    Raises:
        CutoffError: If the document is not a valid state.
    """
    try:
        raw = json.loads(document)
        state = State(**raw)
        for stamp in (state.counting_since, state.warned_at):
            if stamp is not None and datetime.fromisoformat(stamp).tzinfo is None:
                raise ValueError("a stored time has no time zone")
    except (TypeError, ValueError) as error:
        raise CutoffError(f"The stored state is not readable: {error}") from error
    if type(state.tripped) is not bool or type(state.generation) is not int:
        raise CutoffError("The stored state has a value of the wrong type")
    return state


def parse_tally(document: str | None, now: datetime) -> Tally:
    """Read a stored tally, or start one that counts the last day's log files again.

    Args:
        document: JSON as stored, or None.
        now: Current time.

    Returns:
        The tally.
    """
    try:
        raw = json.loads(document or "")
        return Tally(
            read_until=datetime.fromisoformat(raw["read_until"]),
            files=set(raw["files"]),
            sizes={datetime.fromisoformat(at): value for at, value in raw["sizes"].items()},
            requests={datetime.fromisoformat(at): value for at, value in raw["requests"].items()},
            last_event=datetime.fromisoformat(raw["last_event"]) if raw["last_event"] else None,
        )
    except (AttributeError, KeyError, TypeError, ValueError):
        return Tally(read_until=now - DAY)


def dump_tally(tally: Tally) -> str:
    """Write a tally as JSON.

    Args:
        tally: Tally to store.

    Returns:
        The document `parse_tally` reads.
    """
    return json.dumps(
        {
            "read_until": tally.read_until.isoformat(),
            "files": sorted(tally.files),
            "sizes": {at.isoformat(): value for at, value in tally.sizes.items()},
            "requests": {at.isoformat(): value for at, value in tally.requests.items()},
            "last_event": tally.last_event.isoformat() if tally.last_event else None,
        }
    )


def parse_log(data: bytes) -> list[Download]:
    """Read the downloads in one CloudTrail log file, each event once.

    A read counts as signed unless CloudTrail says it was signed in a header, so a changed or
    missing field counts too much instead of too little.

    Args:
        data: The compressed file.

    Returns:
        Every recorded read.
    """
    records = {record["eventID"]: record for record in json.loads(gzip.decompress(data))["Records"]}
    downloads: list[Download] = []
    for record in records.values():
        extra = record.get("additionalEventData") or {}
        size = extra.get("bytesTransferredOut")
        if size is None and record.get("errorCode"):
            size = 0
        downloads.append(
            Download(
                at=datetime.fromisoformat(record["eventTime"]),
                size=None if size is None else float(size),
                signed=extra.get("AuthenticationMethod") != "AuthHeader",
            )
        )
    return downloads


def busiest_window(points: Points) -> float:
    """Return the largest five-minute sum.

    Args:
        points: Sums by minute.

    Returns:
        The largest sum, or zero without points.
    """
    minutes = range(SHORT_WINDOW // MINUTE)
    return max((sum(points.get(start + step * MINUTE, 0) for step in minutes) for start in points), default=0)


def shares(config: Config, tally: Tally) -> dict[str, float]:
    """Return how much of each limit has been used.

    Args:
        config: The cut-off's settings.
        tally: What has been counted.

    Returns:
        The used share of each limit, where 1 is the whole limit.
    """
    used = {
        "bytes_per_5_minutes": busiest_window(tally.sizes),
        "bytes_per_day": sum(tally.sizes.values()),
        "requests_per_5_minutes": busiest_window(tally.requests),
        "requests_per_day": sum(tally.requests.values()),
    }
    return {name: amount / config.limits[name] for name, amount in used.items()}


def count_file(tally: Tally, downloads: Iterable[Download], since: datetime) -> int:
    """Add one log file's reads to the tally.

    Args:
        tally: Tally to add to.
        downloads: Reads in the file.
        since: When counting started. Earlier reads are left out.

    Returns:
        How many successful reads did not say how much was sent.
    """
    unmeasured = 0
    for download in downloads:
        if download.at < since:
            continue
        minute = download.at.replace(second=0, microsecond=0)
        tally.requests[minute] = tally.requests.get(minute, 0) + 1
        if download.signed:
            tally.sizes[minute] = tally.sizes.get(minute, 0) + (download.size or 0)
        unmeasured += download.size is None
        tally.last_event = max(download.at, tally.last_event or download.at)
    return unmeasured


def for_every_role(change: Callable[[str], None], roles: Iterable[str]) -> None:
    """Change every role, so that one failure does not leave the others untouched.

    Args:
        change: Call made with each role name.
        roles: Role names.

    Raises:
        CutoffError: If any role could not be changed, naming each one.
    """
    failures: list[str] = []
    for role in sorted(roles):
        try:
            change(role)
        except Exception as error:  # noqa: BLE001
            failures.append(f"{role}: {error}")
    if failures:
        raise CutoffError(f"Some roles could not be changed: {'; '.join(failures)}")


def hold(config: Config, api: Api) -> None:
    """Attach the deny policy to every listed role that lacks it.

    Args:
        config: The cut-off's settings.
        api: AWS calls.

    Raises:
        CutoffError: If any role could not be blocked.
    """
    for_every_role(api.block, config.roles - api.blocked_roles())


def stop(api: Api) -> None:
    """Stop the trail if it is recording, because refused reads are billed too.

    Args:
        api: AWS calls.
    """
    if api.recording():
        api.stop_recording()


def load(config: Config, api: Api) -> State:
    """Read the state, keeping an existing pause in place when it cannot be read.

    Args:
        config: The cut-off's settings.
        api: AWS calls.

    Returns:
        The state.

    Raises:
        CutoffError: If the state is missing or unreadable.
    """
    try:
        return parse_state(api.read_state())
    except Exception:
        if api.blocked_roles():
            hold(config, api)
        raise


def save(api: Api, state: State) -> None:
    """Store the state.

    Args:
        api: AWS calls.
        state: State to store.
    """
    api.write_state(json.dumps(asdict(state)))


def reopen(config: Config, api: Api, state: State, now: datetime) -> Outcome:
    """Start recording, lift the pause, and report it only once no role has the policy.

    The roles are released in one run and checked in the next, because IAM can
    take a few seconds to show a change.

    Args:
        config: The cut-off's settings.
        api: AWS calls.
        state: Current state.
        now: Current time.

    Returns:
        Whether downloads are reopened or still reopening.

    Raises:
        CutoffError: If any role could not be released.
    """
    if not api.recording():
        api.start_recording()
    blocked = api.blocked_roles()
    if blocked:
        for_every_role(api.unblock, blocked)
        return "reopening"
    api.write_tally(dump_tally(Tally(read_until=now)))
    save(api, State(tripped=False, generation=config.reopen_generation, counting_since=now.isoformat()))
    api.publish(
        f"{config.name}: downloads reopened",
        f"Signed downloads from {config.bucket} work again. Counting restarted at {now.isoformat()}.",
    )
    return "reopened"


def trip(config: Config, api: Api, state: State, limit: str) -> None:
    """Pause signed downloads and say how to reopen them.

    Args:
        config: The cut-off's settings.
        api: AWS calls.
        state: Current state.
        limit: Name of the limit that was passed.
    """
    save(api, replace(state, tripped=True))
    paused = "the pause is incomplete, so some signed downloads may still work. It is retried every five minutes"
    recording = "Recording could not be stopped, so refused reads are still billed. It is retried every five minutes."
    try:
        try:
            hold(config, api)
            paused = "they are paused for everyone"
        finally:
            stop(api)
            recording = "Recording is stopped, so reads are not counted or billed by CloudTrail during the pause."
    finally:
        api.publish(
            f"{config.name}: downloads paused",
            f"Signed downloads from {config.bucket} passed the limit {limit} "
            f"({config.limits[limit]:,.0f}) and {paused}. Uploads still work. {recording}\n\n"
            "To reopen:\n"
            f"1. Find out what caused it. The records are kept for a few days in {config.logs_bucket}.\n"
            f"2. Open a pull request that raises reopen_generation from {config.reopen_generation} "
            f"to {config.reopen_generation + 1} for this environment.\n"
            "3. Merge and apply it. Downloads reopen within about fifteen minutes and another alert confirms it.\n\n"
            "Do not remove or replace a role that can read this bucket until downloads are open again.",
        )


def warn(config: Config, api: Api, state: State, limit: str, now: datetime) -> State:
    """Send one warning a day when half of a limit is used.

    Args:
        config: The cut-off's settings.
        api: AWS calls.
        state: Current state.
        limit: Name of the limit closest to being passed.
        now: Current time.

    Returns:
        The state, with the time of a warning just sent.
    """
    if state.warned_at is not None and now - datetime.fromisoformat(state.warned_at) < DAY:
        return state
    api.publish(
        f"{config.name}: half of a download limit used",
        f"Downloads from {config.bucket} have used at least half of {limit} ({config.limits[limit]:,.0f}). "
        "Signed downloads pause for everyone if the whole limit is used.",
    )
    warned = replace(state, warned_at=now.isoformat())
    save(api, warned)
    return warned


def count(config: Config, api: Api, state: State, since: datetime, now: datetime) -> Outcome:
    """Count new log files, and pause downloads as soon as a limit is passed.

    Each file is counted once. A file that cannot be read is skipped, so that it does not hide
    the others, and tried again on later runs.

    Args:
        config: The cut-off's settings.
        api: AWS calls.
        state: Current state.
        since: When counting started.
        now: Current time.

    Returns:
        Whether downloads stay open or were just paused.

    Raises:
        CutoffError: If a file could not be read, a read did not say how much was sent, or no
            read was recorded lately although test downloads were made.
    """
    tally = parse_tally(api.read_tally(), now)
    oldest = now.replace(second=0, microsecond=0) - DAY + MINUTE
    tally.sizes = {at: value for at, value in tally.sizes.items() if at >= oldest}
    tally.requests = {at: value for at, value in tally.requests.items() if at >= oldest}
    listed = api.log_files(tally.read_until - LATE_FILES)
    new = [key for key in listed if key not in tally.files]
    problems: list[str] = []
    unmeasured = 0
    for key in new:
        try:
            downloads = parse_log(api.log_file(key))
        except Exception as error:  # noqa: BLE001
            problems.append(f"{key} could not be read: {type(error).__name__}")
            continue
        unmeasured += count_file(tally, downloads, max(since, oldest))
        tally.files.add(key)
        used = shares(config, tally)
        limit = max(used, key=lambda name: used[name])
        if used[limit] >= 1:
            trip(config, api, state, limit)
            return "tripped"
    if new:
        tally.files &= set(listed)
        if not problems:
            tally.read_until = now
        api.write_tally(dump_tally(tally))
    used = shares(config, tally)
    limit = max(used, key=lambda name: used[name])
    if used[limit] >= WARNING_SHARE:
        warn(config, api, state, limit, now)
    quiet = now - max(since, tally.last_event or since)
    if quiet >= PROBE_AFTER:
        api.probe()
    if quiet >= BLIND_AFTER:
        problems.append("no read was recorded in an hour, test downloads included, so the limits are not being watched")
    if unmeasured:
        problems.append(f"{unmeasured} reads did not say how much was sent, so the byte limits may be too loose")
    if problems:
        raise CutoffError("; ".join(problems))
    return "open"


def run(config: Config, api: Api, now: datetime) -> Outcome:
    """Make one check.

    Args:
        config: The cut-off's settings.
        api: AWS calls.
        now: Current time.

    Returns:
        What the run found or did.

    Raises:
        CutoffError: If recording had stopped while downloads were open, or a step failed.
    """
    state = load(config, api)
    if config.reopen_generation > state.generation:
        if state.tripped:
            return reopen(config, api, state, now)
        state = replace(state, generation=config.reopen_generation)
        save(api, state)
    if state.tripped:
        try:
            hold(config, api)
        finally:
            stop(api)
        return "paused"
    if state.counting_since is None:
        state = replace(state, counting_since=now.isoformat())
        save(api, state)
    since = datetime.fromisoformat(state.counting_since or now.isoformat())
    recording = api.recording()
    if not recording:
        api.start_recording()
    outcome = count(config, api, state, since, now)
    if not recording and outcome == "open":
        raise CutoffError("Recording had stopped while downloads were open. It was started again")
    return outcome


def first_key(prefix: str, after: datetime) -> str:
    """Return the key just before the first log file named for this time.

    CloudTrail names files `<prefix>YYYY/MM/DD/<account>_CloudTrail_<region>_YYYYMMDDTHHmmZ_<random>.json.gz`,
    so their keys sort by time.

    Args:
        prefix: `AWSLogs/<account>/CloudTrail/<region>/`.
        after: Time to start from.

    Returns:
        A key to list after.
    """
    _, account, _, region, _ = prefix.split("/")
    return f"{prefix}{after:%Y/%m/%d}/{account}_CloudTrail_{region}_{after:%Y%m%dT%H%M}"


class Aws:
    """The cut-off's AWS calls, made with boto3."""

    def __init__(self, environment: Mapping[str, str]) -> None:
        """Create the clients.

        Args:
            environment: The function's environment variables.
        """
        import boto3

        self._environment = environment
        self._ssm: Any = boto3.client("ssm")
        self._cloudtrail: Any = boto3.client("cloudtrail")
        self._iam: Any = boto3.client("iam")
        self._sns: Any = boto3.client("sns")
        self._s3: Any = boto3.client("s3")

    def read_state(self) -> str:
        """Return the stored state document."""
        return self._ssm.get_parameter(Name=self._environment["STATE_PARAMETER"])["Parameter"]["Value"]

    def write_state(self, document: str) -> None:
        """Replace the stored state document."""
        self._ssm.put_parameter(Name=self._environment["STATE_PARAMETER"], Value=document, Overwrite=True)

    def read_tally(self) -> str | None:
        """Return the stored tally, or None when there is none."""
        try:
            return self._read(self._environment["TALLY_KEY"]).decode()
        except self._s3.exceptions.NoSuchKey:
            return None

    def write_tally(self, document: str) -> None:
        """Replace the stored tally."""
        self._s3.put_object(
            Bucket=self._environment["LOGS_BUCKET"], Key=self._environment["TALLY_KEY"], Body=document.encode()
        )

    def log_files(self, after: datetime) -> list[str]:
        """Return the keys of the trail's log files named for this time or later, oldest first."""
        prefix = self._environment["LOGS_PREFIX"]
        pages = self._s3.get_paginator("list_objects_v2").paginate(
            Bucket=self._environment["LOGS_BUCKET"], Prefix=prefix, StartAfter=first_key(prefix, after)
        )
        return [item["Key"] for page in pages for item in page.get("Contents", [])]

    def log_file(self, key: str) -> bytes:
        """Return one compressed log file."""
        return self._read(key)

    def _read(self, key: str) -> bytes:
        """Return one object from the log bucket."""
        return self._s3.get_object(Bucket=self._environment["LOGS_BUCKET"], Key=key)["Body"].read()

    def recording(self) -> bool:
        """Return whether the trail is recording."""
        return self._cloudtrail.get_trail_status(Name=self._environment["TRAIL_ARN"])["IsLogging"]

    def start_recording(self) -> None:
        """Start the trail."""
        self._cloudtrail.start_logging(Name=self._environment["TRAIL_ARN"])

    def stop_recording(self) -> None:
        """Stop the trail, which also stops its charges."""
        self._cloudtrail.stop_logging(Name=self._environment["TRAIL_ARN"])

    def blocked_roles(self) -> set[str]:
        """Return the names of every role the deny policy is attached to."""
        pages = self._iam.get_paginator("list_entities_for_policy").paginate(
            PolicyArn=self._environment["DENY_POLICY_ARN"], EntityFilter="Role"
        )
        return {role["RoleName"] for page in pages for role in page["PolicyRoles"]}

    def block(self, role: str) -> None:
        """Attach the deny policy to a role."""
        self._iam.attach_role_policy(RoleName=role, PolicyArn=self._environment["DENY_POLICY_ARN"])

    def unblock(self, role: str) -> None:
        """Detach the deny policy from a role, accepting that it is already gone."""
        try:
            self._iam.detach_role_policy(RoleName=role, PolicyArn=self._environment["DENY_POLICY_ARN"])
        except self._iam.exceptions.NoSuchEntityException:
            return

    def publish(self, subject: str, message: str) -> None:
        """Send an alert."""
        self._sns.publish(TopicArn=self._environment["ALARM_TOPIC_ARN"], Subject=subject[:100], Message=message)

    def probe(self) -> None:
        """Download the test object."""
        self._s3.get_object(Bucket=self._environment["BUCKET"], Key=self._environment["PROBE_KEY"])["Body"].read()


def handler(event: object, context: object) -> dict[str, str]:
    """Run one check.

    Args:
        event: Ignored. A new log file and the schedule start the same check.
        context: Ignored.

    Returns:
        The outcome.
    """
    config = Config(
        name=os.environ["CUTOFF_NAME"],
        bucket=os.environ["BUCKET"],
        logs_bucket=os.environ["LOGS_BUCKET"],
        roles=frozenset(json.loads(os.environ["ROLE_NAMES"])),
        reopen_generation=int(os.environ["REOPEN_GENERATION"]),
        limits=json.loads(os.environ["LIMITS"]),
    )
    outcome = run(config, Aws(os.environ), datetime.now(UTC))
    print(json.dumps({"outcome": outcome}))
    return {"outcome": outcome}
