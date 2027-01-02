"""Shared fixtures for the breaker suite: a simulated API, clock and AWS clients."""

import copy
import dataclasses
import json
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lambda" / "breaker"))

import breaker

START: datetime = datetime(2027, 1, 10, 12, 0, tzinfo=UTC)
WEBHOOK: str = "POST /hooks"
OTHER: str = "GET /reports"
NORMAL: breaker.Limits = {
    "default": {"rate": 150, "burst": 300},
    "routes": {WEBHOOK: {"rate": 200, "burst": 400}, OTHER: {"rate": 5, "burst": 10}},
}
CLOSED: breaker.Limits = {
    "default": {"rate": 0, "burst": 0},
    "routes": {WEBHOOK: {"rate": 10, "burst": 500}, OTHER: {"rate": 0, "burst": 0}},
}


class World:
    """An in-memory AWS: one stage, its alarms, its request counts, one parameter and one topic."""

    def __init__(self) -> None:
        """Start with an open API, no traffic this month and a freshly seeded parameter."""
        self.now: datetime = START
        self.firing: bool = False
        self.lost_alarms: set[str] = set()
        self.state: str = '{"mode":"open"}'
        self.traffic: dict[datetime, int] = {}
        self.metric_requests: list[dict[str, object]] = []
        self.messages: list[tuple[str, str]] = []
        self.stage_writes: int = 0
        self.state_writes: int = 0
        self.broken: set[str] = set()
        self.stage: breaker.Stage = {}
        self.set_stage(NORMAL)
        self.config: breaker.Config = breaker.Config(
            name="example",
            api_id="abc123",
            stage_name="$default",
            metric_names=("Count",),
            alarm_names=("example-fast",),
            normal=NORMAL,
            closed=CLOSED,
            cooldown_minutes=(15, 60, 240),
            warning_percentages=(50, 80),
            reopen_generation=0,
            monthly_request_limit=1_000,
            protected_minutes=1_440,
            state_parameter="/example/state",
            topic_arn="arn:aws:sns:us-west-2:123456789012:alarms",
        )

    def fail_if_broken(self, service: str) -> None:
        """Raise when a test broke a service.

        Args:
            service: The call's short name.

        Raises:
            RuntimeError: When the service is broken.
        """
        if service in self.broken:
            message = f"{service} is down"
            raise RuntimeError(message)

    def get_stage(self, *, ApiId: str, StageName: str) -> breaker.Stage:
        """Return the live stage."""
        assert (ApiId, StageName) == ("abc123", "$default")
        return copy.deepcopy(self.stage)

    def update_stage(
        self,
        *,
        ApiId: str,
        StageName: str,
        DefaultRouteSettings: breaker.StageSettings,
        RouteSettings: dict[str, breaker.StageSettings],
    ) -> object:
        """Store new settings."""
        assert (ApiId, StageName) == ("abc123", "$default")
        self.fail_if_broken("update_stage")
        self.stage_writes += 1
        self.stage = {"DefaultRouteSettings": DefaultRouteSettings, "RouteSettings": RouteSettings}
        return {}

    def describe_alarms(self, *, AlarmNames: list[str]) -> breaker.AlarmsOutput:
        """Report each alarm that still exists as firing or not."""
        state = "ALARM" if self.firing else "OK"
        found = [name for name in AlarmNames if name not in self.lost_alarms]
        return {"MetricAlarms": [{"AlarmName": name, "StateValue": state} for name in found]}

    def get_metric_data(self, **request: object) -> breaker.MetricOutput:
        """Sum the recorded traffic in the asked period, one page per value."""
        self.fail_if_broken("get_metric_data")
        self.metric_requests.append(request)
        start, end = request["StartTime"], request["EndTime"]
        assert isinstance(start, datetime)
        assert isinstance(end, datetime)
        values = [float(count) for moment, count in self.traffic.items() if start <= moment < end]
        page = int(str(request.get("NextToken", "0")))
        answer: breaker.MetricOutput = {"MetricDataResults": [{"Values": values[page : page + 1]}]}
        if page + 1 < len(values):
            answer["NextToken"] = str(page + 1)
        return answer

    def get_parameter(self, *, Name: str) -> breaker.ParameterOutput:
        """Return the state."""
        assert Name == "/example/state"
        return {"Parameter": {"Value": self.state}}

    def put_parameter(self, *, Name: str, Value: str, Overwrite: bool) -> object:
        """Store the state."""
        assert Name == "/example/state"
        assert Overwrite
        self.fail_if_broken("put_parameter")
        self.state_writes += 1
        self.state = Value
        return {}

    def publish(self, *, TopicArn: str, Subject: str, Message: str) -> object:
        """Record an alert."""
        assert TopicArn == self.config.topic_arn
        self.fail_if_broken("publish")
        self.messages.append((Subject, Message))
        return {}

    def set_stage(self, limits: breaker.Limits) -> None:
        """Write limits to the stage as Terraform would.

        Args:
            limits: The throttles.
        """
        self.stage = {
            "DefaultRouteSettings": breaker.with_throttle({"DetailedMetricsEnabled": False}, limits["default"]),
            "RouteSettings": {
                key: breaker.with_throttle({"DetailedMetricsEnabled": True}, throttle)
                for key, throttle in limits["routes"].items()
            },
        }

    def has(self, limits: breaker.Limits) -> bool:
        """Whether the live stage carries a set of limits.

        Args:
            limits: The expected throttles.

        Returns:
            True when it does.
        """
        return breaker.stage_matches(self.stage, limits)

    def run(self) -> breaker.Report:
        """Invoke the breaker once at the current time.

        Returns:
            Its report.
        """
        clients = breaker.Clients(gateway=self, cloudwatch=self, ssm=self, sns=self)
        return breaker.Breaker(self.config, clients, self.now).run()

    def trip(self) -> breaker.Report:
        """Fire the alarm for one invocation, first waiting out a cool-down in progress.

        Returns:
            The report of the invocation that saw the alarm.
        """
        until = json.loads(self.state).get("until")
        if until is not None:
            self.now = datetime.fromisoformat(until)
            self.run()
        self.firing = True
        report = self.run()
        self.firing = False
        return report

    def reopen(self) -> breaker.Report:
        """Raise reopen_generation as a Terraform apply would, and run once.

        Returns:
            The report.
        """
        self.config = dataclasses.replace(self.config, reopen_generation=self.config.reopen_generation + 1)
        return self.run()

    def after(self, **delta: float) -> breaker.Report:
        """Move the clock and run one scheduled invocation.

        Args:
            **delta: `timedelta` arguments.

        Returns:
            The report.
        """
        self.now += timedelta(**delta)
        return self.run()

    def subjects(self) -> list[str]:
        """List the alert headlines sent so far.

        Returns:
            Subjects without the breaker's name.
        """
        return [subject.removeprefix("example API: ") for subject, _ in self.messages]


@pytest.fixture
def world() -> World:
    """Return a fresh simulated API."""
    return World()
