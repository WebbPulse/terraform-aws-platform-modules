"""Behavior of the signed download cut-off."""

import gzip
import json
from dataclasses import replace
from datetime import UTC, datetime, timedelta

import cutoff
import pytest
from conftest import PREFIX, World


def trip(world: World) -> None:
    """Pass the five-minute byte limit and run one check."""
    world.record(5_000)
    assert world.run() == "tripped"


def test_ordinary_downloads_change_nothing(world: World) -> None:
    """Traffic under half of every limit leaves downloads open and sends nothing."""
    world.record(2_000)
    assert world.run() == "open"
    assert not world.attached
    assert not world.messages
    assert world.is_recording


@pytest.mark.parametrize(
    ("size", "count", "ages"),
    [(1_000, 1, range(5)), (1_000, 1, range(0, 120, 6)), (1, 40, range(5)), (1, 50, range(0, 120, 6))],
)
def test_each_limit_blocks_every_reader(world: World, size: int, count: int, ages: range) -> None:
    """Bytes and requests each trip over five minutes and over a day."""
    world.now = world.now.replace(second=0)
    for age in ages:
        world.record(size, count, minutes_ago=age)
    assert world.run() == "tripped"
    assert world.attached == {"api", "worker"}
    assert len(world.messages) == 1
    assert "raises reopen_generation from 0 to 1" in world.messages[0]
    assert "example-logs" in world.messages[0]


def test_refused_reads_trip_the_request_limit(world: World) -> None:
    """A refused read is billed like any other, so a flood of them also ends the recording."""
    world.record(None, 200, error="AccessDenied")
    assert world.run() == "tripped"
    assert not world.is_recording


def test_the_applications_own_reads_count_as_requests_but_not_bytes(world: World) -> None:
    """A large read by the application does not pause everyone's links."""
    world.record(50_000, signed=False)
    assert world.run() == "open"
    world.record(1, 200, signed=False)
    assert world.run() == "tripped"


def test_a_read_of_unknown_kind_counts_as_signed(world: World) -> None:
    """A field CloudTrail drops makes the limit stricter, not looser."""
    event = world.event(5_000)
    del event["additionalEventData"]["AuthenticationMethod"]
    world.deliver([event])
    assert world.run() == "tripped"


def test_late_and_unordered_events_are_counted_by_when_they_happened(world: World) -> None:
    """A burst that arrives late, newest first and over several files still trips."""
    for age in (50, 51, 52, 49, 48):
        world.record(1_000, minutes_ago=age)
    assert world.run() == "tripped"


def test_a_file_is_counted_once(world: World) -> None:
    """Runs that list the same file again do not add it again."""
    world.record(2_400)
    assert {world.run() for _ in range(20)} == {"open"}
    assert not world.messages


def test_a_repeated_event_in_a_file_is_counted_once(world: World) -> None:
    """A duplicate record does not count twice."""
    event = world.event(2_400)
    world.deliver([event, event, event])
    assert world.run() == "open"
    assert not world.messages


def test_a_file_named_earlier_but_written_later_is_counted(world: World) -> None:
    """Listing starts an hour back, so a slow delivery is not skipped."""
    key = world.record(5_000)
    data = world.files.pop(key)
    assert world.run(30) == "open"
    world.record(1)
    assert world.run() == "open"
    world.files[key] = data
    assert world.run() == "tripped"


def test_files_from_an_outage_are_all_counted(world: World) -> None:
    """After hours without a run, every file since the last one is read."""
    world.record(5_000)
    for _ in range(5):
        world.now += timedelta(hours=1)
        world.record(1)
    assert world.run() == "tripped"


@pytest.mark.parametrize("document", [None, "", "[]", "{}"])
def test_a_lost_tally_is_rebuilt_from_the_logs(world: World, document: str | None) -> None:
    """Losing the count does not reset the limit."""
    world.record(4_000)
    assert world.run() == "open"
    world.tally = document
    world.record(1_000, minutes_ago=5)
    assert world.run() == "tripped"


def test_counts_older_than_a_day_are_dropped(world: World) -> None:
    """Yesterday's downloads do not use up today's limit."""
    for _ in range(4):
        world.record(4_000)
        assert world.run(10) == "open"
    for _ in range(24 * 12):
        world.run()
    world.record(4_500)
    assert world.run() == "open"
    assert world.tally is not None
    assert len(json.loads(world.tally)["files"]) < 20


def test_one_warning_at_half_a_limit(world: World) -> None:
    """Half of a limit sends one warning, not one a run."""
    world.record(2_500)
    assert [world.run(), world.run()] == ["open", "open"]
    assert len(world.messages) == 1
    assert "half" in world.messages[0]


def test_a_pause_never_lifts_by_itself(world: World) -> None:
    """Quiet does not reopen downloads, and a lost policy or a restarted trail is put right."""
    trip(world)
    world.attached.discard("api")
    world.is_recording = True
    assert world.run(60 * 48) == "paused"
    assert world.attached == {"api", "worker"}
    assert not world.is_recording
    assert "probe" not in world.calls


def test_a_partial_block_is_finished_on_the_next_run(world: World) -> None:
    """A role that could not be blocked fails the run, still alerts, still stops recording and is retried."""
    world.broken = {"block api"}
    world.record(5_000)
    with pytest.raises(RuntimeError, match="block api"):
        world.run()
    assert world.attached == {"worker"}
    assert not world.is_recording
    assert len(world.messages) == 1
    assert "the pause is incomplete" in world.messages[0]
    assert "paused for everyone" not in world.messages[0]
    world.broken = set()
    assert world.run() == "paused"
    assert world.attached == {"api", "worker"}


def test_a_failed_stop_alerts_fails_every_run_and_is_retried(world: World) -> None:
    """Recording that goes on during a pause costs money, so it cannot pass quietly."""
    world.broken = {"stop_recording"}
    world.record(5_000)
    for _ in range(2):
        with pytest.raises(RuntimeError, match="stop_recording"):
            world.run()
    assert world.attached == {"api", "worker"}
    assert "Recording could not be stopped" in world.messages[0]
    world.broken = set()
    assert world.run() == "paused"
    assert not world.is_recording


def test_a_higher_generation_reopens_and_restarts_counting(world: World) -> None:
    """Recording starts before any role is released, and old traffic is not counted again."""
    trip(world)
    world.calls.clear()
    world.config = replace(world.config, reopen_generation=1)
    assert world.run() == "reopening"
    assert world.calls.index("start_recording") < world.calls.index("unblock api")
    assert len(world.messages) == 1
    assert world.run() == "reopened"
    assert not world.attached
    assert world.is_recording
    assert "reopened" in world.messages[1]
    assert world.run() == "open"
    world.record(5_000)
    assert world.run() == "tripped"


def test_a_failed_restart_keeps_the_pause(world: World) -> None:
    """Downloads never reopen uncounted."""
    trip(world)
    world.config = replace(world.config, reopen_generation=1)
    world.broken = {"start_recording"}
    with pytest.raises(RuntimeError, match="start_recording"):
        world.run()
    assert world.attached == {"api", "worker"}


def test_recording_that_stopped_while_open_is_restarted_and_reported(world: World) -> None:
    """Somebody stopping the trail cannot switch the limits off quietly."""
    world.is_recording = False
    with pytest.raises(RuntimeError, match="Recording had stopped"):
        world.run()
    assert world.is_recording
    assert world.run() == "open"


@pytest.mark.parametrize("generation", [0, -1])
def test_the_same_or_a_lower_generation_keeps_the_pause(world: World, generation: int) -> None:
    """An ordinary apply does not reopen downloads."""
    trip(world)
    world.config = replace(world.config, reopen_generation=generation)
    assert world.run() == "paused"
    assert world.attached == {"api", "worker"}


def test_a_generation_seen_while_open_is_used_up(world: World) -> None:
    """A number raised before a trip cannot lift that later pause."""
    world.config = replace(world.config, reopen_generation=1)
    assert world.run() == "open"
    trip(world)
    assert world.run() == "paused"


def test_a_role_that_left_the_list_blocks_reopening(world: World) -> None:
    """A blocked role the function may no longer change fails the run instead of being forgotten."""
    trip(world)
    world.config = replace(world.config, roles=frozenset({"worker"}), reopen_generation=1)
    world.broken = {"unblock api"}
    with pytest.raises(RuntimeError, match="unblock api"):
        world.run()
    assert world.attached == {"api"}
    assert json.loads(world.state)["tripped"] is True


@pytest.mark.parametrize(
    "document",
    ["", "{}", '{"tripped":"no","generation":1}', '{"tripped":false,"generation":0,"warned_at":"2027-01-01T00:00:00"}'],
)
def test_unreadable_state_fails_and_keeps_an_existing_pause(world: World, document: str) -> None:
    """Without readable state nothing is reopened, whatever the generation says."""
    trip(world)
    world.attached.discard("worker")
    world.state = document
    world.config = replace(world.config, reopen_generation=9)
    with pytest.raises(Exception, match="stored state"):
        world.run()
    assert world.attached == {"api", "worker"}


def test_unreadable_state_while_open_fails_without_blocking(world: World) -> None:
    """A lost parameter raises an alarm but does not pause downloads."""
    world.broken = {"read_state"}
    with pytest.raises(RuntimeError, match="read_state"):
        world.run()
    assert not world.attached


@pytest.mark.parametrize("call", ["read_tally", "write_tally", "log_files", "recording", "publish"])
def test_a_failed_call_fails_the_run(world: World, call: str) -> None:
    """Nothing the cut-off depends on can fail silently."""
    world.record(2_500)
    world.broken = {call}
    with pytest.raises(RuntimeError, match=call):
        world.run()


def test_an_unreadable_file_neither_hides_the_others_nor_is_forgotten(world: World) -> None:
    """The run fails and the file is tried again, while the rest still trips."""
    key = world.record(1_000)
    good, world.files[key] = world.files[key], b"not gzip"
    world.record(3_000)
    for _ in range(2):
        with pytest.raises(RuntimeError, match="could not be read"):
            world.run()
    world.files[key] = good
    world.record(1_000, minutes_ago=10)
    assert world.run() == "tripped"


def test_a_read_without_a_size_fails_the_run(world: World) -> None:
    """The byte limits are only as good as the sizes, so a missing one is reported."""
    world.record(None)
    with pytest.raises(RuntimeError, match="did not say how much"):
        world.run()
    assert world.run() == "open"


def test_a_quiet_bucket_is_tested_and_stays_open(world: World) -> None:
    """A test download every half hour or so shows that reads are still recorded."""
    world.probes = 0
    for _ in range(24 * 12):
        assert world.run() == "open"
    assert 24 <= world.probes <= 48


def test_ordinary_downloads_replace_the_test(world: World) -> None:
    """A recorded download already shows that the records arrive."""
    world.probes = 0
    for _ in range(24):
        world.record(1)
        assert world.run() == "open"
    assert world.probes == 0


def test_records_that_stop_arriving_fail_the_run_within_about_an_hour(world: World) -> None:
    """Without records the limits are blind, and that raises the alarm."""
    world.probes_are_recorded = False
    passed = 0
    with pytest.raises(RuntimeError, match="no read was recorded in an hour"):
        while world.run() == "open":
            passed += 5
    assert passed <= 65


def test_first_key_sorts_just_before_the_files_of_that_minute() -> None:
    """CloudTrail's own naming decides which files a listing returns."""
    name = "2027/01/09/123456789012_CloudTrail_us-west-2_20270109T{}Z_AbCd.json.gz"
    start = cutoff.first_key(PREFIX, datetime(2027, 1, 9, 23, 55, tzinfo=UTC))
    assert PREFIX + name.format("2350") < start < PREFIX + name.format("2355")
    assert start < PREFIX + "2027/01/10/123456789012_CloudTrail_us-west-2_20270110T0000Z_AbCd.json.gz"


def test_a_file_without_records_holds_no_downloads() -> None:
    """An empty file is not an error."""
    assert cutoff.parse_log(gzip.compress(b'{"Records": []}')) == []
