"""Close an API Gateway API that is being flooded, and reopen it after a cool-down.

One scheduled invocation a minute reads the API's own trip alarms and, every five
minutes, adds the requests the API let through to this month's total. A firing
alarm, or a month past its limit, sets the stage's throttles to the closed limits
and records it in one SSM parameter, which Terraform reads so that an apply does
not reopen the API. Only one invocation runs at a time, so two runs never undo each
other's work.

Nobody invokes it by hand. To reopen an API early, an operator raises `reopen_generation`
in Terraform. The next invocation sees a number above the last one it acted on, reopens the
API once and remembers the number, so an ordinary apply never reopens anything.

Opening and closing change the stage first and are recorded second. If the record fails,
the next invocation repeats the decision instead of trusting a record of something
that never happened. Without protected routes it cannot tell a closure it failed to
record from one made by something else, so it leaves the API closed and alerts.

A stage found at zero on every route when this function did not put it there was shut
by something else. It is reported once and left alone until `reopen_generation` is raised.
"""

import dataclasses
import json
import logging
import os
from collections.abc import Mapping
from datetime import UTC, datetime, timedelta
from typing import Any, Literal, NotRequired, Protocol, Self, TypedDict, cast

logger: logging.Logger = logging.getLogger()
logger.setLevel(logging.INFO)

type Mode = Literal["open", "cooling", "month"]

BUCKET: timedelta = timedelta(minutes=5)
METRIC_LAG: timedelta = timedelta(minutes=3)
TRIP_WINDOW: timedelta = timedelta(hours=24)
MAX_TRIPS: int = 50
FULL_PERCENTAGE: int = 100
MODES: tuple[Mode, ...] = ("open", "cooling", "month")
SUBJECT_LIMIT: int = 100


class Throttle(TypedDict):
    """A rate in requests per second and a burst."""

    rate: float
    burst: int


SHUT: Throttle = {"rate": 0, "burst": 0}


class Limits(TypedDict):
    """A stage's throttles: the default, and one entry per route with its own."""

    default: Throttle
    routes: dict[str, Throttle]


class StageSettings(TypedDict, total=False):
    """The API Gateway route settings this function reads and writes back."""

    DataTraceEnabled: bool
    DetailedMetricsEnabled: bool
    LoggingLevel: str
    ThrottlingBurstLimit: int
    ThrottlingRateLimit: float


class Stage(TypedDict, total=False):
    """The parts of a GetStage answer this function reads."""

    DefaultRouteSettings: StageSettings
    RouteSettings: dict[str, StageSettings]


class Report(TypedDict):
    """What every invocation returns."""

    mode: Mode
    reason: str
    since: str | None
    until: str | None
    month: str
    requests: int
    monthly_request_limit: int
    trips_last_24h: int
    protected_routes_open: bool


class AlarmOutput(TypedDict):
    """One alarm in a DescribeAlarms answer."""

    AlarmName: str
    StateValue: str


class AlarmsOutput(TypedDict):
    """A DescribeAlarms answer."""

    MetricAlarms: list[AlarmOutput]


class MetricResult(TypedDict):
    """One series in a GetMetricData answer."""

    Values: list[float]


class MetricOutput(TypedDict):
    """A GetMetricData answer."""

    MetricDataResults: list[MetricResult]
    NextToken: NotRequired[str]


class ParameterValue(TypedDict):
    """The value inside a GetParameter answer."""

    Value: str


class ParameterOutput(TypedDict):
    """A GetParameter answer."""

    Parameter: ParameterValue


class GatewayClient(Protocol):
    """The API Gateway v2 calls used."""

    def get_stage(self, *, ApiId: str, StageName: str) -> Stage:
        """Read a stage."""
        ...

    def update_stage(
        self,
        *,
        ApiId: str,
        StageName: str,
        DefaultRouteSettings: StageSettings,
        RouteSettings: dict[str, StageSettings],
    ) -> object:
        """Change a stage."""
        ...


class CloudWatchClient(Protocol):
    """The CloudWatch calls used."""

    def describe_alarms(self, *, AlarmNames: list[str]) -> AlarmsOutput:
        """Read alarms by name."""
        ...

    def get_metric_data(self, **request: Any) -> MetricOutput:  # noqa: ANN401
        """Read metric series."""
        ...


class SsmClient(Protocol):
    """The Parameter Store calls used."""

    def get_parameter(self, *, Name: str) -> ParameterOutput:
        """Read a parameter."""
        ...

    def put_parameter(self, *, Name: str, Value: str, Overwrite: bool) -> object:
        """Write a parameter."""
        ...


class SnsClient(Protocol):
    """The SNS call used."""

    def publish(self, *, TopicArn: str, Subject: str, Message: str) -> object:
        """Publish a message."""
        ...


@dataclasses.dataclass(frozen=True)
class Clients:
    """The AWS clients one invocation uses."""

    gateway: GatewayClient
    cloudwatch: CloudWatchClient
    ssm: SsmClient
    sns: SnsClient


@dataclasses.dataclass(frozen=True)
class Config:
    """The function's settings, read once from its environment.

    Attributes:
        name: Breaker name, used in alerts.
        api_id: The API this breaker owns.
        stage_name: The stage whose throttles it changes.
        metric_names: Request count metrics, summed.
        alarm_names: Trip alarms; any one firing trips the breaker.
        normal: Throttles while open.
        closed: Throttles while closed, protected routes included.
        cooldown_minutes: Wait after the first, second and later trips in 24 hours. Trips
            past the end of the list repeat its last entry.
        warning_percentages: Percentages of the monthly limit that send an alert.
        reopen_generation: Raised in Terraform to reopen the API once.
        monthly_request_limit: Requests let through in a calendar month before closing.
        protected_minutes: Closed minutes in a month that protected routes stay open for.
        state_parameter: SSM parameter holding the state.
        topic_arn: SNS topic alerts go to.
    """

    name: str
    api_id: str
    stage_name: str
    metric_names: tuple[str, ...]
    alarm_names: tuple[str, ...]
    normal: Limits
    closed: Limits
    cooldown_minutes: tuple[int, ...]
    warning_percentages: tuple[int, ...]
    reopen_generation: int
    monthly_request_limit: int
    protected_minutes: int
    state_parameter: str
    topic_arn: str

    @classmethod
    def from_environment(cls, environment: Mapping[str, str]) -> Self:
        """Read the settings Terraform put in the environment.

        Args:
            environment: The process environment.

        Returns:
            The settings.

        Raises:
            KeyError: When a variable is missing.
        """
        return cls(
            name=environment["BREAKER_NAME"],
            api_id=environment["API_ID"],
            stage_name=environment["STAGE_NAME"],
            metric_names=tuple(json.loads(environment["METRIC_NAMES"])),
            alarm_names=tuple(json.loads(environment["ALARM_NAMES"])),
            normal=cast("Limits", json.loads(environment["NORMAL_LIMITS"])),
            closed=cast("Limits", json.loads(environment["CLOSED_LIMITS"])),
            cooldown_minutes=tuple(json.loads(environment["COOLDOWN_MINUTES"])),
            warning_percentages=tuple(cast("list[int]", json.loads(environment["WARNING_PERCENTAGES"]))),
            reopen_generation=int(environment["REOPEN_GENERATION"]),
            monthly_request_limit=int(environment["MONTHLY_REQUEST_LIMIT"]),
            protected_minutes=int(environment["PROTECTED_MINUTES"]),
            state_parameter=environment["STATE_PARAMETER"],
            topic_arn=environment["ALARM_TOPIC_ARN"],
        )


@dataclasses.dataclass(frozen=True)
class State:
    """What the breaker remembers between invocations.

    Attributes:
        month: The calendar month the counters belong to, as YYYY-MM in UTC.
        counted_through: End of the last five minutes added to `requests`.
        mode: Open, cooling down, or closed for the month.
        reason: Why it is closed, in words.
        since: When it closed.
        until: When it may reopen; None when open.
        trips: Trips in the last 24 hours, the latest 50 at most, so the record fits its parameter.
        requests: Requests let through this month.
        warned: Percentages of the monthly limit already alerted.
        closed_seconds: Time spent closed this month, the current closure excluded.
        protected: Whether protected routes are still open while closed.
        shut_reported: Whether the alert about a stage shut by something else has gone out.
        reopened_generation: The last `reopen_generation` acted on.
    """

    month: str
    counted_through: datetime
    mode: Mode = "open"
    reason: str = ""
    since: datetime | None = None
    until: datetime | None = None
    trips: tuple[datetime, ...] = ()
    requests: int = 0
    warned: tuple[int, ...] = ()
    closed_seconds: int = 0
    protected: bool = True
    shut_reported: bool = False
    reopened_generation: int = 0

    def to_json(self) -> str:
        """Serialize for the state parameter.

        Returns:
            A JSON object with ISO 8601 times.
        """
        document = dataclasses.asdict(self)
        return json.dumps(document, default=lambda value: value.isoformat(), separators=(",", ":"))


def month_start(moment: datetime) -> datetime:
    """Return the first instant of a moment's calendar month.

    Args:
        moment: An aware UTC time.

    Returns:
        Midnight on the first of that month.
    """
    return moment.replace(day=1, hour=0, minute=0, second=0, microsecond=0)


def next_month(moment: datetime) -> datetime:
    """Return the first instant of the following calendar month.

    Args:
        moment: An aware UTC time.

    Returns:
        Midnight on the first of the next month.
    """
    return month_start(month_start(moment) + timedelta(days=32))


def floor_bucket(moment: datetime) -> datetime:
    """Round a time down to a five minute boundary.

    Args:
        moment: An aware UTC time.

    Returns:
        The boundary at or before it.
    """
    return moment.replace(minute=moment.minute - moment.minute % 5, second=0, microsecond=0)


def fresh_state(now: datetime, generation: int) -> State:
    """Return an open state whose count starts at the beginning of the month.

    It takes the current generation as done, so a new or replaced record never reopens an API.

    Args:
        now: The current time.
        generation: The configured `reopen_generation`.

    Returns:
        The state a new breaker starts from.
    """
    return State(month=f"{now:%Y-%m}", counted_through=month_start(now), reopened_generation=generation)


def parse_state(document: str, now: datetime, generation: int) -> State:
    """Read the state parameter, starting afresh when it holds nothing usable.

    A breaker that stopped on a damaged record would protect nothing, so a record it
    cannot read is logged and replaced.

    Args:
        document: The parameter's value.
        now: The current time.
        generation: The configured `reopen_generation`.

    Returns:
        The recorded state, or a fresh one.
    """
    try:
        raw = json.loads(document)
        if raw == {"mode": "open"}:
            return fresh_state(now, generation)
        return State(
            month=str(raw["month"]),
            counted_through=datetime.fromisoformat(raw["counted_through"]),
            mode=MODES[MODES.index(raw["mode"])],
            reason=str(raw["reason"]),
            since=datetime.fromisoformat(raw["since"]) if raw["since"] else None,
            until=datetime.fromisoformat(raw["until"]) if raw["until"] else None,
            trips=tuple(datetime.fromisoformat(trip) for trip in raw["trips"]),
            requests=int(raw["requests"]),
            warned=tuple(int(percentage) for percentage in raw["warned"]),
            closed_seconds=int(raw["closed_seconds"]),
            protected=bool(raw["protected"]),
            shut_reported=bool(raw["shut_reported"]),
            reopened_generation=int(raw["reopened_generation"]),
        )
    except (KeyError, TypeError, ValueError):
        logger.exception("state_unreadable")
        return fresh_state(now, generation)


def same_throttle(settings: StageSettings, throttle: Throttle) -> bool:
    """Compare live settings with a throttle.

    Args:
        settings: Settings read from the stage.
        throttle: The wanted rate and burst.

    Returns:
        Whether both numbers match.
    """
    return (
        settings.get("ThrottlingRateLimit") == throttle["rate"]
        and settings.get("ThrottlingBurstLimit") == throttle["burst"]
    )


def stage_matches(stage: Stage, limits: Limits) -> bool:
    """Compare a live stage with a set of limits.

    Args:
        stage: The stage as read.
        limits: The wanted throttles.

    Returns:
        Whether the default and every listed route match.
    """
    routes = stage.get("RouteSettings", {})
    return same_throttle(stage.get("DefaultRouteSettings", {}), limits["default"]) and all(
        same_throttle(routes.get(key, {}), throttle) for key, throttle in limits["routes"].items()
    )


def unlisted_routes(stage: Stage, limits: Limits) -> list[str]:
    """Name the routes with settings on the stage that the breaker was not given.

    Args:
        stage: The stage as read.
        limits: Either set of limits; both list the same routes.

    Returns:
        Route keys, sorted.
    """
    return sorted(stage.get("RouteSettings", {}).keys() - limits["routes"].keys())


def is_shut(stage: Stage) -> bool:
    """Tell whether a live stage refuses everything.

    Args:
        stage: The stage as read.

    Returns:
        Whether the default and every route with its own settings are at zero.
    """
    settings = [stage.get("DefaultRouteSettings", {}), *stage.get("RouteSettings", {}).values()]
    return all(same_throttle(entry, SHUT) for entry in settings)


def with_throttle(settings: StageSettings, throttle: Throttle) -> StageSettings:
    """Replace only the throttles in live settings, keeping logging and metrics.

    Args:
        settings: Settings read from the stage.
        throttle: The new rate and burst.

    Returns:
        The settings to write.
    """
    return {**settings, "ThrottlingRateLimit": throttle["rate"], "ThrottlingBurstLimit": throttle["burst"]}


def without_protection(limits: Limits) -> Limits:
    """Close every route, protected ones included.

    Args:
        limits: The closed limits.

    Returns:
        The same routes, all at zero.
    """
    return {
        "default": SHUT,
        "routes": dict.fromkeys(limits["routes"], SHUT),
    }


class Breaker:
    """One invocation's view of the API, its state and the clock."""

    def __init__(self, config: Config, clients: Clients, now: datetime) -> None:
        """Bind the settings, clients and time.

        Args:
            config: The function's settings.
            clients: AWS clients.
            now: The current time, aware and in UTC.
        """
        self.config: Config = config
        self.clients: Clients = clients
        self.now: datetime = now
        self.failures: list[Exception] = []

    def run(self) -> Report:
        """Do one scheduled invocation.

        Returns:
            The state afterwards.

        Raises:
            Exception: The first alert that could not be sent or alarm that could not be
                read, once the work is done, so that neither keeps the API open.
        """
        value = self.clients.ssm.get_parameter(Name=self.config.state_parameter)["Parameter"]["Value"]
        state = self.tick(parse_state(value, self.now, self.config.reopen_generation))
        if state.to_json() != value:
            self.save(state)
        if self.failures:
            raise self.failures[0]
        return self.report(state)

    def tick(self, state: State) -> State:
        """Decide what one scheduled invocation should do.

        A raised `reopen_generation` comes first. Then the alarms, so nothing about counting
        can delay closing the API.

        Args:
            state: The recorded state.

        Returns:
            The new state, which the caller records when it changed.
        """
        shut_by_others = self.shut_by_others(state)
        state = self.roll_month(state)
        if self.config.reopen_generation > state.reopened_generation:
            if shut_by_others or state.mode != "open":
                cause = f"reopen_generation was raised to {self.config.reopen_generation}"
                return self.restore(self.count(state), cause, by_hand=True)
            state = dataclasses.replace(state, reopened_generation=self.config.reopen_generation)
        if shut_by_others:
            return self.leave_shut(state)
        state = dataclasses.replace(state, shut_reported=False)
        firing = self.firing_alarms()
        if state.mode == "open" and firing:
            return self.trip(state, f"{', '.join(firing)} fired")
        state = self.warn(self.count(state))
        if state.mode != "month" and state.requests >= self.config.monthly_request_limit:
            return self.close_for_month(state)
        if state.mode == "open":
            return self.keep_open(state)
        if state.until is not None and self.now >= state.until and not firing:
            return self.restore(state, "the cool-down ended and traffic is back under the trip points")
        return self.keep_closed(state)

    def roll_month(self, state: State) -> State:
        """Start new counters when the calendar month has changed.

        Args:
            state: The recorded state.

        Returns:
            The state, with this month's counters.
        """
        month = f"{self.now:%Y-%m}"
        if state.month == month:
            return state
        return dataclasses.replace(
            state,
            month=month,
            counted_through=month_start(self.now),
            requests=0,
            warned=(),
            closed_seconds=0,
            protected=True,
        )

    def count(self, state: State) -> State:
        """Add the requests let through since the last count.

        Only whole five minute periods that CloudWatch has had time to fill are read.
        While closed, counting stops at the period in which the API closed, because most
        later requests were refused.

        Args:
            state: The recorded state.

        Returns:
            The state with the new total.
        """
        end = floor_bucket(self.now - METRIC_LAG)
        if state.since is not None:
            end = min(end, floor_bucket(state.since) + BUCKET)
        if end <= state.counted_through:
            return state
        requests = state.requests + self.sum_requests(state.counted_through, end)
        return dataclasses.replace(state, requests=requests, counted_through=end)

    def sum_requests(self, start: datetime, end: datetime) -> int:
        """Sum the API's request metrics over a period.

        Args:
            start: First five minute boundary.
            end: Last five minute boundary, excluded.

        Returns:
            The number of requests.
        """
        queries = [
            {
                "Id": f"m{index}",
                "MetricStat": {
                    "Metric": {
                        "Namespace": "AWS/ApiGateway",
                        "MetricName": metric,
                        "Dimensions": [
                            {"Name": "ApiId", "Value": self.config.api_id},
                            {"Name": "Stage", "Value": self.config.stage_name},
                        ],
                    },
                    "Period": int(BUCKET.total_seconds()),
                    "Stat": "Sum",
                },
            }
            for index, metric in enumerate(self.config.metric_names)
        ]
        request: dict[str, object] = {"MetricDataQueries": queries, "StartTime": start, "EndTime": end}
        total = 0.0
        while True:
            answer = self.clients.cloudwatch.get_metric_data(**request)
            total += sum(sum(series["Values"]) for series in answer["MetricDataResults"])
            token = answer.get("NextToken")
            if not token:
                return round(total)
            request["NextToken"] = token

    def warn(self, state: State) -> State:
        """Alert once at each percentage of the monthly limit.

        Args:
            state: The counted state.

        Returns:
            The state, remembering the alerts sent.
        """
        percentage = 100 * state.requests / self.config.monthly_request_limit
        due = tuple(
            level for level in self.config.warning_percentages if level <= percentage and level not in state.warned
        )
        if due and percentage < FULL_PERCENTAGE:
            self.alert(
                f"{max(due)}% of this month's requests used",
                f"{state.requests:,} of {self.config.monthly_request_limit:,} requests since the start of "
                f"{state.month}. The API closes at the limit. If this is real growth, raise monthly_request_limit.",
            )
        return dataclasses.replace(state, warned=state.warned + due) if due else state

    def firing_alarms(self) -> list[str]:
        """Name the trip alarms in ALARM.

        An alarm missing from the answer is kept for `run` to raise at the end, after the
        alarms that were returned and the monthly limit have been acted on.

        Returns:
            Alarm names, sorted.
        """
        answer = self.clients.cloudwatch.describe_alarms(AlarmNames=list(self.config.alarm_names))
        missing = set(self.config.alarm_names) - {alarm["AlarmName"] for alarm in answer["MetricAlarms"]}
        if missing:
            self.failures.append(LookupError(f"trip alarms not found: {', '.join(sorted(missing))}"))
        return sorted(alarm["AlarmName"] for alarm in answer["MetricAlarms"] if alarm["StateValue"] == "ALARM")

    def trip(self, state: State, cause: str) -> State:
        """Close the API and schedule its return.

        Args:
            state: The current state.
            cause: What tripped it, in words.

        Returns:
            The recorded closed state.
        """
        recent = (*(trip for trip in state.trips if self.now - trip < TRIP_WINDOW), self.now)[-MAX_TRIPS:]
        wait = self.config.cooldown_minutes[min(len(recent), len(self.config.cooldown_minutes)) - 1]
        closed = dataclasses.replace(
            self.end_closure(state),
            mode="cooling",
            reason=cause,
            since=self.now,
            until=self.now + timedelta(minutes=wait),
            trips=recent,
        )
        if len(recent) > len(self.config.cooldown_minutes):
            return self.close(closed, f"repeated trips, someone should look ({len(recent)} in 24 hours)")
        return self.close(closed)

    def close_for_month(self, state: State) -> State:
        """Close the API until the next calendar month.

        Args:
            state: The current state, open or cooling.

        Returns:
            The recorded closed state.
        """
        closed = dataclasses.replace(
            self.end_closure(state),
            mode="month",
            reason=f"{state.requests:,} requests passed the monthly limit of {self.config.monthly_request_limit:,}",
            since=self.now,
            until=next_month(self.now),
        )
        return self.close(closed, "closed for the month")

    def close(self, state: State, headline: str = "closed") -> State:
        """Write the closed limits, record the state and alert.

        Args:
            state: The closed state to record.
            headline: The alert's subject.

        Returns:
            The same state.
        """
        unlisted = self.apply(self.closed_limits(state))
        self.save(state)
        ending = (
            f"It reopens by itself after {state.until:%Y-%m-%d %H:%M} UTC, once traffic is back under the trip points."
        )
        extra = (
            f" The breaker was not given the limits of {', '.join(unlisted)}, so they reopen with the default limit. "
            "Add them to route_settings."
            if unlisted
            else ""
        )
        self.alert(headline, f"The API now refuses requests: {state.reason}. {ending}{extra}", reopening=True)
        return state

    def keep_closed(self, state: State) -> State:
        """Hold the closed limits, and close protected routes once their time is spent.

        That last step is recorded before it is done, so that a failure in between is not
        taken for a shutdown by something else.

        Args:
            state: The closed state.

        Returns:
            The state, changed when protected routes closed.
        """
        spent = self.closed_time(state) >= timedelta(minutes=self.config.protected_minutes).total_seconds()
        closing = spent and state.protected and bool(self.protected_routes())
        if closing:
            state = dataclasses.replace(state, protected=False)
            self.save(state)
        limits = self.closed_limits(state)
        stage = self.stage()
        open_routes = [
            key
            for key in unlisted_routes(stage, limits)
            if not same_throttle(stage.get("RouteSettings", {}).get(key, {}), SHUT)
        ]
        if open_routes or not stage_matches(stage, limits):
            logger.warning(json.dumps({"event": "closed_limits_reapplied"}))
            self.apply(limits)
        if closing:
            self.alert(
                "protected routes closed",
                f"The API has been closed for {self.config.protected_minutes:,} minutes this month, so "
                f"{', '.join(self.protected_routes())} now refuse requests too.",
                reopening=True,
            )
        return state

    def keep_open(self, state: State) -> State:
        """Undo closed limits left behind by an apply planned while the API was closed.

        Args:
            state: The open state.

        Returns:
            The same state.
        """
        if self.protected_routes() and stage_matches(self.stage(), self.config.closed):
            logger.warning(json.dumps({"event": "normal_limits_reapplied"}))
            self.apply(self.config.normal)
        return state

    def shut_by_others(self, state: State) -> bool:
        """Tell whether something other than this function shut the stage.

        Args:
            state: The state as recorded, before a new month changes it.

        Returns:
            Whether the stage refuses everything although the recorded state leaves some
            route open.
        """
        leaves_a_route_open = state.mode == "open" or (state.protected and bool(self.protected_routes()))
        return leaves_a_route_open and is_shut(self.stage())

    def leave_shut(self, state: State) -> State:
        """Leave a stage that something else shut as it is, and alert once.

        Args:
            state: The current state.

        Returns:
            The state, remembering the alert.
        """
        if not state.shut_reported:
            self.alert(
                "shut by something else",
                "Every route is at zero and this breaker did not do it, so it will not reopen the API by itself. "
                "Either the organization's cost kill switch fired, or a Terraform apply planned while the API was "
                "closed landed after it reopened, or a closure could not be recorded. If the kill switch fired, "
                "release that first.",
                reopening=True,
            )
        return dataclasses.replace(state, shut_reported=True)

    def restore(self, state: State, cause: str, *, by_hand: bool = False) -> State:
        """Reopen the API with its normal limits.

        Counting resumes here, unless the requests just before the closure are not counted
        yet. Then it goes on from where it was, which may add refused requests but never
        misses one that was let through.

        Args:
            state: The current state.
            cause: Why it reopens, in words.
            by_hand: Whether `reopen_generation` asked. That marks it done, clears the trips, and
                after a monthly closure allows one more full month's limit.

        Returns:
            The recorded open state.
        """
        resume = state.since is not None and state.counted_through >= floor_bucket(state.since) + BUCKET
        fresh_allowance = by_hand and state.requests >= self.config.monthly_request_limit
        restored = dataclasses.replace(
            self.end_closure(state),
            mode="open",
            reason="",
            since=None,
            until=None,
            trips=() if by_hand else state.trips,
            requests=0 if fresh_allowance else state.requests,
            warned=() if fresh_allowance else state.warned,
            counted_through=max(state.counted_through, floor_bucket(self.now)) if resume else state.counted_through,
            shut_reported=False,
            reopened_generation=self.config.reopen_generation if by_hand else state.reopened_generation,
        )
        self.apply(self.config.normal)
        self.save(restored)
        self.alert("reopened", f"Normal limits are back: {cause}.")
        return restored

    def end_closure(self, state: State) -> State:
        """Add a closure's length to the month's closed time.

        Args:
            state: The state being left.

        Returns:
            The state with the closure counted.
        """
        return dataclasses.replace(state, closed_seconds=int(self.closed_time(state)))

    def closed_time(self, state: State) -> float:
        """Return the seconds spent closed this month, the current closure included.

        Args:
            state: Any state.

        Returns:
            Seconds.
        """
        if state.since is None:
            return state.closed_seconds
        return state.closed_seconds + (self.now - max(state.since, month_start(self.now))).total_seconds()

    def protected_routes(self) -> list[str]:
        """Name the routes that keep a limit above zero while closed.

        Returns:
            Route keys, sorted.
        """
        return sorted(key for key, throttle in self.config.closed["routes"].items() if throttle["rate"] > 0)

    def closed_limits(self, state: State) -> Limits:
        """Return the limits a closed state calls for.

        Args:
            state: The closed state.

        Returns:
            The closed limits, without protected routes once their time is spent.
        """
        return self.config.closed if state.protected else without_protection(self.config.closed)

    def stage(self) -> Stage:
        """Read the live stage.

        Returns:
            The stage.
        """
        return self.clients.gateway.get_stage(ApiId=self.config.api_id, StageName=self.config.stage_name)

    def apply(self, limits: Limits) -> list[str]:
        """Write limits to the stage, leaving every other route setting as it is.

        Routes the breaker was not given close with the rest. They reopen with the default
        limit, and one that is not at zero is left alone.

        Args:
            limits: The throttles to write.

        Returns:
            The routes the breaker was not given.
        """
        stage = self.stage()
        routes = stage.get("RouteSettings", {})
        unlisted = unlisted_routes(stage, limits)
        closing = same_throttle(with_throttle({}, limits["default"]), SHUT)
        changing = [key for key in unlisted if closing or same_throttle(routes[key], SHUT)]
        self.clients.gateway.update_stage(
            ApiId=self.config.api_id,
            StageName=self.config.stage_name,
            DefaultRouteSettings=with_throttle(stage.get("DefaultRouteSettings", {}), limits["default"]),
            RouteSettings={
                **routes,
                **{key: with_throttle(routes[key], limits["default"]) for key in changing},
                **{key: with_throttle(routes.get(key, {}), throttle) for key, throttle in limits["routes"].items()},
            },
        )
        return unlisted

    def save(self, state: State) -> None:
        """Record the state.

        Args:
            state: The state to write.
        """
        self.clients.ssm.put_parameter(Name=self.config.state_parameter, Value=state.to_json(), Overwrite=True)

    def alert(self, headline: str, detail: str, *, reopening: bool = False) -> None:
        """Log an event and publish it to the alarm topic.

        A failure to publish is kept for `run` to raise at the end.

        Args:
            headline: A few words for the subject.
            detail: The message.
            reopening: Whether to add how to reopen the API early.
        """
        logger.warning(json.dumps({"event": "breaker_alert", "headline": headline, "detail": detail}))
        steps = (
            "\n\nTo reopen it early, find the cause first. Then open a pull request that raises reopen_generation "
            f"above {self.config.reopen_generation} on the {self.config.name} api-cost-breaker module, have it "
            "reviewed and apply it. The API reopens within about two minutes of the apply. If a trip alarm is still "
            "firing, it closes again."
            if reopening
            else ""
        )
        try:
            self.clients.sns.publish(
                TopicArn=self.config.topic_arn,
                Subject=f"{self.config.name} API: {headline}"[:SUBJECT_LIMIT],
                Message=f"{detail}{steps}\n\nAPI {self.config.api_id}, stage {self.config.stage_name}.",
            )
        except Exception as error:
            logger.exception("alert_not_sent")
            self.failures.append(error)

    def report(self, state: State) -> Report:
        """Summarize a state for the caller.

        Args:
            state: The state to describe.

        Returns:
            The report.
        """
        return {
            "mode": state.mode,
            "reason": state.reason,
            "since": state.since.isoformat() if state.since else None,
            "until": state.until.isoformat() if state.until else None,
            "month": state.month,
            "requests": state.requests,
            "monthly_request_limit": self.config.monthly_request_limit,
            "trips_last_24h": sum(1 for trip in state.trips if self.now - trip < TRIP_WINDOW),
            "protected_routes_open": state.protected,
        }


def build_clients() -> Clients:
    """Create the AWS clients.

    Returns:
        The clients.
    """
    import boto3  # noqa: PLC0415

    return Clients(
        gateway=cast("GatewayClient", boto3.client("apigatewayv2")),
        cloudwatch=cast("CloudWatchClient", boto3.client("cloudwatch")),
        ssm=cast("SsmClient", boto3.client("ssm")),
        sns=cast("SnsClient", boto3.client("sns")),
    )


def handler(_event: object, _context: object) -> Report:
    """Run one scheduled invocation.

    Args:
        _event: The schedule's event, unused.
        _context: The Lambda context, unused.

    Returns:
        The breaker's state afterwards.
    """
    report = Breaker(Config.from_environment(os.environ), build_clients(), datetime.now(UTC)).run()
    logger.info(json.dumps({"event": "breaker_ran", **report}))
    return report
