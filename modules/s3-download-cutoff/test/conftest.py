"""Shared fixtures for the cut-off suite: a simulated bucket, its roles and its trail."""

import gzip
import json
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lambda" / "cutoff"))

import cutoff

START: datetime = datetime(2027, 1, 10, 12, 0, tzinfo=UTC)
PREFIX: str = "AWSLogs/123456789012/CloudTrail/us-west-2/"
LIMITS: dict[str, float] = {
    "bytes_per_5_minutes": 5_000,
    "bytes_per_day": 20_000,
    "requests_per_5_minutes": 200,
    "requests_per_day": 1_000,
}


class World:
    """An in-memory AWS with one bucket, its reader roles, one trail, one parameter and one topic."""

    def __init__(self) -> None:
        """Start open and recording, with no downloads and a freshly seeded parameter."""
        self.now: datetime = START
        self.state: str = '{"tripped":false,"generation":0}'
        self.tally: str | None = None
        self.files: dict[str, bytes] = {}
        self.is_recording: bool = True
        self.attached: set[str] = set()
        self.messages: list[str] = []
        self.broken: set[str] = set()
        self.calls: list[str] = []
        self.probes: int = 0
        self.probes_are_recorded: bool = True
        self.events: int = 0
        self.config: cutoff.Config = cutoff.Config(
            name="example-s3-download-cutoff",
            bucket="example-files",
            logs_bucket="example-logs",
            roles=frozenset({"api", "worker"}),
            reopen_generation=0,
            limits=LIMITS,
        )

    def call(self, name: str) -> None:
        """Note a call, and raise when a test has broken it."""
        self.calls.append(name)
        if name in self.broken:
            raise RuntimeError(f"{name} failed")

    def read_state(self) -> str:
        """Return the parameter value."""
        self.call("read_state")
        return self.state

    def write_state(self, document: str) -> None:
        """Replace the parameter value."""
        self.call("write_state")
        self.state = document

    def read_tally(self) -> str | None:
        """Return the stored tally."""
        self.call("read_tally")
        return self.tally

    def write_tally(self, document: str) -> None:
        """Replace the stored tally."""
        self.call("write_tally")
        self.tally = document

    def log_files(self, after: datetime) -> list[str]:
        """Return the log files that sort after this time."""
        self.call("log_files")
        return sorted(key for key in self.files if key > cutoff.first_key(PREFIX, after))

    def log_file(self, key: str) -> bytes:
        """Return one log file."""
        self.call("log_file")
        return self.files[key]

    def recording(self) -> bool:
        """Return whether the trail records."""
        self.call("recording")
        return self.is_recording

    def start_recording(self) -> None:
        """Start the trail."""
        self.call("start_recording")
        self.is_recording = True

    def stop_recording(self) -> None:
        """Stop the trail."""
        self.call("stop_recording")
        self.is_recording = False

    def blocked_roles(self) -> set[str]:
        """Return the roles with the deny policy."""
        return set(self.attached)

    def block(self, role: str) -> None:
        """Attach the deny policy."""
        self.call(f"block {role}")
        self.attached.add(role)

    def unblock(self, role: str) -> None:
        """Detach the deny policy."""
        self.call(f"unblock {role}")
        self.attached.discard(role)

    def publish(self, subject: str, message: str) -> None:
        """Record an alert."""
        self.call("publish")
        self.messages.append(f"{subject}\n{message}")

    def probe(self) -> None:
        """Make a test download, which the trail normally records."""
        self.call("probe")
        self.probes += 1
        if self.probes_are_recorded and self.is_recording:
            self.record(1_024, signed=False)

    def event(self, size: int | None, minutes_ago: int = 0, *, signed: bool = True, error: str | None = None) -> dict:
        """Return one CloudTrail record."""
        self.events += 1
        extra: dict[str, object] = {"AuthenticationMethod": "QueryString" if signed else "AuthHeader"}
        if size is not None:
            extra["bytesTransferredOut"] = size
        record: dict[str, object] = {
            "eventID": f"event-{self.events}",
            "eventTime": f"{self.now - timedelta(minutes=minutes_ago):%Y-%m-%dT%H:%M:%SZ}",
            "additionalEventData": extra,
        }
        return record | ({"errorCode": error} if error else {})

    def deliver(self, records: list[dict]) -> str:
        """Write one log file named for the current time and return its key."""
        key = f"{PREFIX}{self.now:%Y/%m/%d}/123456789012_CloudTrail_us-west-2_{self.now:%Y%m%dT%H%MZ}_{len(self.files):06}.json.gz"
        self.files[key] = gzip.compress(json.dumps({"Records": records}).encode())
        return key

    def record(
        self, size: int | None, count: int = 1, minutes_ago: int = 0, *, signed: bool = True, error: str | None = None
    ) -> str:
        """Deliver a log file holding this many equal downloads."""
        return self.deliver([self.event(size, minutes_ago, signed=signed, error=error) for _ in range(count)])

    def run(self, minutes: int = 5) -> cutoff.Outcome:
        """Advance the clock and make one check."""
        self.now += timedelta(minutes=minutes)
        return cutoff.run(self.config, self, self.now)


@pytest.fixture
def world() -> World:
    """Return a simulated AWS whose cut-off has been counting for two hours."""
    simulated = World()
    for _ in range(24):
        assert simulated.run() == "open"
    simulated.calls.clear()
    return simulated
