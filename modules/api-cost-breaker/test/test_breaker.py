"""Tests for the breaker, driven through whole invocations against a simulated API."""

import dataclasses
import json
from datetime import UTC, datetime, timedelta

import breaker
import pytest
from conftest import CLOSED, NORMAL, OTHER, START, WEBHOOK, World

SHUT: breaker.Limits = breaker.without_protection(CLOSED)


def test_a_quiet_api_is_left_alone(world: World) -> None:
    """An open breaker writes its first record and then nothing until five minutes pass."""
    assert world.run()["mode"] == "open"
    assert world.state_writes == 1
    world.after(minutes=1)
    assert world.state_writes == 1
    assert world.stage_writes == 0
    assert world.messages == []


def test_a_firing_alarm_closes_everything_but_protected_routes(world: World) -> None:
    """The default and ordinary routes drop to zero and the webhook keeps its closed limit."""
    world.firing = True
    report = world.run()
    assert report["mode"] == "cooling"
    assert report["until"] == (START + timedelta(minutes=15)).isoformat()
    assert world.has(CLOSED)
    assert world.stage["RouteSettings"][WEBHOOK]["ThrottlingRateLimit"] == 10
    assert world.subjects() == ["closed"]
    assert "example-fast fired" in world.messages[0][1]


def test_only_throttles_change_on_the_stage(world: World) -> None:
    """Metrics and logging settings survive a trip and a reopening."""
    before = json.dumps(world.stage, sort_keys=True)
    world.trip()
    assert world.stage["DefaultRouteSettings"]["DetailedMetricsEnabled"] is False
    assert world.stage["RouteSettings"][OTHER]["DetailedMetricsEnabled"] is True
    world.reopen()
    assert json.dumps(world.stage, sort_keys=True) == before


def test_it_reopens_after_the_cooldown(world: World) -> None:
    """It waits the whole cool-down, then restores the normal limits and says so."""
    world.firing = True
    world.run()
    world.firing = False
    assert world.after(minutes=14)["mode"] == "cooling"
    assert world.after(minutes=1)["mode"] == "open"
    assert world.has(NORMAL)
    assert world.subjects() == ["closed", "reopened"]


def test_it_stays_closed_while_the_alarm_still_fires(world: World) -> None:
    """A flood that outlasts the cool-down does not get the API back."""
    world.firing = True
    world.run()
    assert world.after(minutes=30)["mode"] == "cooling"
    assert world.has(CLOSED)
    world.firing = False
    assert world.after(minutes=1)["mode"] == "open"


def test_repeats_wait_longer_and_always_reopen(world: World) -> None:
    """Trips in one day wait 15, 60 and 240 minutes, and every later one 240 again."""
    for minutes in (15, 60, 240, 240, 240):
        world.firing = True
        report = world.after(minutes=1)
        assert report["until"] == (world.now + timedelta(minutes=minutes)).isoformat()
        world.firing = False
        assert world.after(minutes=minutes)["mode"] == "open"
        assert world.has(NORMAL)


def test_the_fourth_trip_in_a_day_sends_its_own_alert(world: World) -> None:
    """Someone is told to look, although the API still comes back by itself."""
    for _ in range(4):
        world.trip()
    assert world.subjects() == ["closed", "reopened"] * 3 + ["repeated trips, someone should look (4 in 24 hours)"]
    assert "It reopens by itself after" in world.messages[-1][1]
    world.trip()
    assert world.subjects()[-1] == "repeated trips, someone should look (5 in 24 hours)"


def test_repeated_trips_through_a_month_cannot_pass_the_monthly_limit(world: World) -> None:
    """A flood that returns at every reopening is stopped by the month's total."""
    world.now = datetime(2027, 1, 1, tzinfo=UTC)
    month_end = datetime(2027, 2, 1, tzinfo=UTC)
    burst = 10
    trips = 0
    reached: datetime | None = None
    while world.now < month_end:
        is_open = world.stage["DefaultRouteSettings"]["ThrottlingRateLimit"] > 0
        if is_open:
            world.traffic[world.now] = burst
        world.firing = is_open
        report = world.after(minutes=1)
        trips += is_open and report["mode"] == "cooling"
        if report["mode"] == "month" and reached is None:
            reached = world.now
    assert trips > 50
    assert reached is not None
    assert reached < month_end - timedelta(days=1)
    assert 1_000 <= sum(world.traffic.values()) <= 1_000 + burst
    assert "closed for the month" in world.subjects()
    world.firing = False
    assert (world.run()["mode"], world.has(NORMAL)) == ("open", True)


@pytest.mark.parametrize("early", [False, True])
def test_reopening_before_the_last_requests_are_counted_still_counts_them(world: World, early: bool) -> None:
    """The five minutes in which the API closed are never skipped."""
    world.config = dataclasses.replace(world.config, cooldown_minutes=(5,))
    world.run()
    world.traffic = {START: 200}
    world.trip()
    world.now += timedelta(minutes=5)
    assert (world.reopen() if early else world.run())["mode"] == "open"
    assert world.after(minutes=10)["requests"] == 200


def test_trips_older_than_a_day_are_forgotten(world: World) -> None:
    """Yesterday's trip does not lengthen today's cool-down."""
    world.trip()
    world.after(minutes=15)
    world.firing = True
    report = world.after(hours=25)
    assert report["trips_last_24h"] == 1
    assert report["until"] == (world.now + timedelta(minutes=15)).isoformat()


def test_reopening_by_hand_clears_the_trips(world: World) -> None:
    """After reopening through Terraform the next trip starts from the shortest cool-down."""
    for _ in range(3):
        world.trip()
    report = world.reopen()
    assert (report["mode"], report["trips_last_24h"]) == ("open", 0)
    assert world.has(NORMAL)
    assert world.trip()["until"] == (world.now + timedelta(minutes=15)).isoformat()


def test_requests_add_up_across_pages_and_invocations(world: World) -> None:
    """The count starts at the month's first minute and never counts a period twice."""
    world.traffic = {datetime(2027, 1, 1, tzinfo=UTC): 100, START - timedelta(minutes=10): 50}
    assert world.run()["requests"] == 150
    world.traffic[START] = 25
    assert world.after(minutes=5)["requests"] == 150
    assert world.after(minutes=3)["requests"] == 175
    asked = len(world.metric_requests)
    assert world.after(minutes=1)["requests"] == 175
    assert len(world.metric_requests) == asked


def test_warnings_go_out_once_each(world: World) -> None:
    """Half and four fifths of the month's limit alert once."""
    world.traffic = {START - timedelta(hours=1): 500}
    world.run()
    world.after(minutes=10)
    world.traffic[world.now] = 300
    world.after(minutes=10)
    world.after(minutes=10)
    assert world.subjects() == ["50% of this month's requests used", "80% of this month's requests used"]


def test_warnings_follow_the_chosen_percentages(world: World) -> None:
    """An API that chose 70% hears at 70% and not at the defaults."""
    world.config = dataclasses.replace(world.config, warning_percentages=(70,))
    world.traffic = {START - timedelta(hours=1): 690}
    world.run()
    assert world.subjects() == []
    world.after(minutes=10)
    world.traffic[world.now] = 10
    world.after(minutes=10)
    world.after(minutes=10)
    assert world.subjects() == ["70% of this month's requests used"]


def test_the_monthly_limit_closes_until_next_month(world: World) -> None:
    """A slow flood that never fires an alarm is stopped by the month's total."""
    world.traffic = {START - timedelta(hours=1): 1_000}
    report = world.run()
    assert (report["mode"], report["until"]) == ("month", "2027-02-01T00:00:00+00:00")
    assert world.has(CLOSED)
    world.now = datetime(2027, 1, 31, 23, 59, tzinfo=UTC)
    assert world.run()["mode"] == "month"
    report = world.after(minutes=1)
    assert (report["mode"], report["month"], report["requests"]) == ("open", "2027-02", 0)
    assert world.has(NORMAL)


def test_reopening_a_monthly_closure_allows_one_more_limit(world: World) -> None:
    """Without a new allowance the next invocation would close the API again."""
    world.traffic = {START - timedelta(hours=1): 1_000}
    world.run()
    assert world.reopen()["requests"] == 0
    assert world.after(minutes=10)["mode"] == "open"


def test_requests_refused_while_closed_are_not_counted(world: World) -> None:
    """The count covers the minutes up to the closure and resumes at the reopening."""
    world.firing = True
    world.traffic = {START - timedelta(minutes=5): 200}
    world.run()
    world.firing = False
    world.traffic[START + timedelta(minutes=5)] = 700
    assert world.after(minutes=10)["requests"] == 200
    world.after(minutes=5)
    world.traffic[world.now] = 30
    assert world.after(minutes=10)["requests"] == 230


def test_protected_routes_close_once_their_minutes_are_spent(world: World) -> None:
    """A long closure cannot be billed for ever through a protected route."""
    world.traffic = {START - timedelta(hours=1): 1_000}
    world.run()
    world.after(minutes=1_439)
    assert world.has(CLOSED)
    report = world.after(minutes=1)
    assert report["protected_routes_open"] is False
    assert world.has(SHUT)
    assert world.subjects()[-1] == "protected routes closed"
    sent = len(world.messages)
    world.after(minutes=1)
    assert len(world.messages) == sent
    world.reopen()
    assert world.has(NORMAL)


@pytest.mark.parametrize("service", ["put_parameter", "update_stage"])
def test_closing_protected_routes_survives_a_failure(world: World, service: str) -> None:
    """Whichever half fails, the next run finishes the job and the API still reopens by itself."""
    world.config = dataclasses.replace(world.config, protected_minutes=5)
    world.trip()
    world.broken = {service}
    with pytest.raises(RuntimeError):
        world.after(minutes=5)
    world.broken = set()
    world.after(minutes=1)
    assert world.has(SHUT)
    assert world.after(minutes=9)["mode"] == "open"


def test_many_trips_keep_the_record_small(world: World) -> None:
    """A day of short cool-downs still fits a standard parameter of 4 KB."""
    world.config = dataclasses.replace(world.config, cooldown_minutes=(5,))
    for _ in range(200):
        world.now += timedelta(minutes=5, microseconds=1)
        world.trip()
    assert len(world.state) < 4_096


def test_closed_minutes_add_up_over_a_month_and_reset(world: World) -> None:
    """Short closures share one allowance, and a new month renews it."""
    world.config = dataclasses.replace(world.config, protected_minutes=20)
    world.trip()
    world.after(minutes=15)
    world.trip()
    assert world.after(minutes=4)["protected_routes_open"] is True
    assert world.after(minutes=1)["protected_routes_open"] is False
    world.now = datetime(2027, 2, 1, tzinfo=UTC)
    assert world.run()["protected_routes_open"] is True


def test_an_apply_cannot_reopen_a_closed_api(world: World) -> None:
    """Normal limits written by anyone else are closed again within a minute."""
    world.trip()
    world.set_stage(NORMAL)
    world.after(minutes=1)
    assert world.has(CLOSED)


def test_an_apply_planned_while_closed_does_not_close_an_open_api(world: World) -> None:
    """Closed limits left by a stale plan are undone."""
    world.set_stage(CLOSED)
    world.run()
    assert world.has(NORMAL)


def test_an_open_breaker_leaves_a_fully_zeroed_stage_alone(world: World) -> None:
    """Something else shut it, so the breaker says so once and waits for a person."""
    world.set_stage(SHUT)
    world.run()
    world.after(minutes=1)
    assert world.has(SHUT)
    assert world.stage_writes == 0
    assert world.subjects() == ["shut by something else"]
    assert "kill switch" in world.messages[0][1]
    assert "Terraform apply" in world.messages[0][1]
    assert "raises reopen_generation above 0" in world.messages[0][1]
    world.reopen()
    assert world.has(NORMAL)


def test_a_second_shutdown_is_reported_again(world: World) -> None:
    """The one alert is per shutdown, not per breaker."""
    for _ in range(2):
        world.set_stage(SHUT)
        world.after(minutes=1)
        world.set_stage(NORMAL)
        world.after(minutes=1)
    assert world.subjects() == ["shut by something else"] * 2


def test_a_closed_breaker_does_not_reopen_what_something_else_shut(world: World) -> None:
    """Neither the protected routes nor the end of the cool-down undoes a full shutdown."""
    world.trip()
    world.set_stage(SHUT)
    world.after(minutes=1)
    world.after(minutes=60)
    assert world.has(SHUT)
    assert world.subjects() == ["closed", "shut by something else"]
    world.trip()
    assert world.has(SHUT)
    world.reopen()
    assert world.has(NORMAL)


def test_the_monthly_reopening_does_not_undo_a_full_shutdown(world: World) -> None:
    """A new month does not reopen an API that something else shut."""
    world.traffic = {START - timedelta(hours=1): 1_000}
    world.run()
    world.set_stage(SHUT)
    world.now = datetime(2027, 2, 1, tzinfo=UTC)
    world.run()
    assert world.has(SHUT)


def test_a_new_month_reopens_protected_routes_of_a_closed_api(world: World) -> None:
    """Zeros the breaker wrote itself are not mistaken for someone else's."""
    world.config = dataclasses.replace(world.config, protected_minutes=10)
    world.now = datetime(2027, 1, 31, 23, 49, tzinfo=UTC)
    world.trip()
    world.after(minutes=10)
    assert world.has(SHUT)
    world.firing = True
    world.now = datetime(2027, 2, 1, 0, 4, tzinfo=UTC)
    world.run()
    assert world.has(CLOSED)
    assert "shut by something else" not in world.subjects()


def test_reopening_after_a_scheduled_run_sticks(world: World) -> None:
    """A scheduled run that saw the API closed leaves nothing that closes it again."""
    world.trip()
    world.after(minutes=1)
    world.reopen()
    assert world.after(minutes=1)["mode"] == "open"
    assert world.has(NORMAL)


def test_routes_the_breaker_was_not_given_close_too(world: World) -> None:
    """A limit set outside the module is not a way past the breaker, and the alert names it."""
    extra = "GET /extra"
    world.stage["RouteSettings"][extra] = {"ThrottlingRateLimit": 50, "ThrottlingBurstLimit": 50}
    world.trip()
    assert world.stage["RouteSettings"][extra]["ThrottlingRateLimit"] == 0
    assert extra in world.messages[0][1]
    world.stage["RouteSettings"][extra] = {"ThrottlingRateLimit": 50, "ThrottlingBurstLimit": 50}
    world.after(minutes=1)
    assert world.stage["RouteSettings"][extra]["ThrottlingRateLimit"] == 0
    world.reopen()
    assert world.stage["RouteSettings"][extra]["ThrottlingRateLimit"] == NORMAL["default"]["rate"]


def test_a_missing_alarm_fails_the_run_after_the_others_are_acted_on(world: World) -> None:
    """A deleted alarm is not read as a quiet one, and does not stop the rest."""
    world.config = dataclasses.replace(world.config, alarm_names=("example-fast", "example-sustained"))
    world.lost_alarms = {"example-sustained"}
    with pytest.raises(LookupError, match="example-sustained"):
        world.run()
    world.firing = True
    with pytest.raises(LookupError):
        world.run()
    assert world.has(CLOSED)


def test_an_unrecorded_closure_reopens_once_the_flood_ends(world: World) -> None:
    """If the record failed and the alarm cleared, the open record wins."""
    world.firing = True
    world.broken = {"put_parameter"}
    with pytest.raises(RuntimeError):
        world.run()
    world.broken = set()
    world.firing = False
    world.after(minutes=1)
    assert world.has(NORMAL)


def test_a_broken_topic_does_not_keep_the_api_open(world: World) -> None:
    """The API closes and the invocation still fails, so the errors alarm fires."""
    world.firing = True
    world.broken = {"publish"}
    with pytest.raises(RuntimeError, match="publish is down"):
        world.run()
    assert world.has(CLOSED)
    assert json.loads(world.state)["mode"] == "cooling"


def test_a_broken_count_does_not_keep_the_api_open(world: World) -> None:
    """Closing on an alarm never waits for the monthly count."""
    world.firing = True
    world.broken = {"get_metric_data"}
    assert world.run()["mode"] == "cooling"
    assert world.has(CLOSED)


def test_a_trip_that_was_not_recorded_is_repeated(world: World) -> None:
    """The stage closes first, and the next invocation records it as one trip."""
    world.firing = True
    world.broken = {"put_parameter"}
    with pytest.raises(RuntimeError):
        world.run()
    assert world.has(CLOSED)
    world.broken = set()
    assert world.after(minutes=1)["trips_last_24h"] == 1


def test_a_failed_stage_write_is_not_recorded(world: World) -> None:
    """The state never claims a closure that did not happen."""
    world.firing = True
    world.broken = {"update_stage"}
    with pytest.raises(RuntimeError):
        world.run()
    assert world.state == '{"mode":"open"}'


@pytest.mark.parametrize("damaged", ["", "[]", "{}", '{"mode":"ajar"}', '{"mode":"month"}'])
def test_a_damaged_record_is_replaced(world: World, damaged: str) -> None:
    """A breaker that cannot read its record still protects the API."""
    world.state = damaged
    world.firing = True
    assert world.run()["mode"] == "cooling"


def test_alerts_say_how_to_reopen(world: World) -> None:
    """A closing alert carries the Terraform steps, and a reopening one does not."""
    world.trip()
    assert "raises reopen_generation above 0 on the example api-cost-breaker module" in world.messages[0][1]
    world.reopen()
    assert "pull request" not in world.messages[1][1]


def test_an_ordinary_apply_never_reopens(world: World) -> None:
    """A generation already acted on, or lowered since, leaves a closed API closed."""
    world.trip()
    world.reopen()
    world.trip()
    assert world.after(minutes=1)["mode"] == "cooling"
    world.config = dataclasses.replace(world.config, reopen_generation=0)
    assert world.after(minutes=1)["mode"] == "cooling"
    assert world.has(CLOSED)


def test_raising_the_generation_while_open_is_not_saved_up(world: World) -> None:
    """It is spent at once, so it cannot reopen a later closure."""
    world.run()
    world.reopen()
    assert (world.stage_writes, world.messages) == (0, [])
    world.trip()
    assert world.after(minutes=1)["mode"] == "cooling"


@pytest.mark.parametrize("record", ['{"mode":"open"}', "damaged"])
def test_a_new_record_takes_the_generation_as_done(world: World, record: str) -> None:
    """Losing the record does not reopen an API that something else shut."""
    world.config = dataclasses.replace(world.config, reopen_generation=3)
    world.state = record
    world.set_stage(SHUT)
    world.run()
    assert world.has(SHUT)


@pytest.mark.parametrize("service", ["put_parameter", "update_stage"])
def test_a_reopening_that_failed_is_repeated(world: World, service: str) -> None:
    """The generation counts as done only once the API is open and the record is written."""
    world.trip()
    world.broken = {service}
    with pytest.raises(RuntimeError):
        world.reopen()
    world.broken = set()
    assert world.after(minutes=1)["mode"] == "open"
    assert world.has(NORMAL)


def test_reopening_during_a_flood_closes_again(world: World) -> None:
    """A reopening is no way past an alarm that still fires."""
    world.trip()
    world.firing = True
    assert world.reopen()["mode"] == "open"
    assert world.after(minutes=1)["mode"] == "cooling"


def test_raising_the_limit_with_the_generation_keeps_the_count(world: World) -> None:
    """A higher limit allows only the difference, and by itself reopens nothing."""
    world.traffic = {START - timedelta(hours=1): 1_000}
    world.run()
    world.config = dataclasses.replace(world.config, monthly_request_limit=1_500)
    assert world.after(minutes=1)["mode"] == "month"
    report = world.reopen()
    assert (report["mode"], report["requests"]) == ("open", 1_000)


def test_a_websocket_api_sums_both_metrics(world: World) -> None:
    """Every configured metric is asked for."""
    world.config = dataclasses.replace(world.config, metric_names=("ConnectCount", "MessageCount"))
    world.run()
    queries = world.metric_requests[0]["MetricDataQueries"]
    assert isinstance(queries, list)
    assert [query["MetricStat"]["Metric"]["MetricName"] for query in queries] == ["ConnectCount", "MessageCount"]


def test_the_environment_becomes_the_config() -> None:
    """The variables Terraform sets are the ones the function reads."""
    config = breaker.Config.from_environment(
        {
            "BREAKER_NAME": "example",
            "API_ID": "abc123",
            "STAGE_NAME": "$default",
            "METRIC_NAMES": '["Count"]',
            "ALARM_NAMES": '["example-fast"]',
            "NORMAL_LIMITS": json.dumps(NORMAL),
            "CLOSED_LIMITS": json.dumps(CLOSED),
            "COOLDOWN_MINUTES": "[15,60,240]",
            "WARNING_PERCENTAGES": "[50, 80]",
            "REOPEN_GENERATION": "0",
            "MONTHLY_REQUEST_LIMIT": "1000",
            "PROTECTED_MINUTES": "1440",
            "STATE_PARAMETER": "/example/state",
            "ALARM_TOPIC_ARN": "arn:aws:sns:us-west-2:123456789012:alarms",
        }
    )
    assert config == World().config
