import copy
import datetime
import json
import pathlib
import re
import time

import pytest

ENV = {
    "NAME": "demo",
    "REGION": "us-east-1",
    "ACCOUNT_ID": "123456789012",
    "DISTRIBUTION_ID": "EDIST",
    "ASG_NAME": "demo-asg",
    "LOCK_PARAMETER": "/demo/edge/repoint-lock",
    "PENDING_PARAMETER": "/demo/edge/repoint-pending",
    "ROLES": json.dumps(
        [
            {
                "role": "web",
                "origin_id": "demo",
                "name_suffix": "",
                "ssm_parameter": "/demo/edge/vpc-origin/web",
                "primary": True,
            },
            {
                "role": "api",
                "origin_id": "demo-api",
                "name_suffix": "-api",
                "ssm_parameter": "/demo/edge/vpc-origin/api",
                "primary": False,
            },
        ]
    ),
    "AWS_DEFAULT_REGION": "us-east-1",
}
INSTANCE = "i-0abc"
DNS = "ip-10-20-0-79.ec2.internal"
ARN = f"arn:aws:ec2:us-east-1:123456789012:instance/{INSTANCE}"


@pytest.fixture
def repoint(monkeypatch):
    for key, value in ENV.items():
        monkeypatch.setenv(key, value)
    import repoint

    return repoint


class FakeContext:
    def __init__(self, remaining_ms=900_000):
        self.remaining_ms = remaining_ms

    def get_remaining_time_in_millis(self):
        return self.remaining_ms


class Clock:
    """A controllable monotonic clock; its context reports what is left of
    `total_seconds` since the clock was made."""

    def __init__(self, monkeypatch, repoint, total_seconds):
        self.now = 1000.0
        self.start = self.now
        self.total = total_seconds
        monkeypatch.setattr(repoint, "_monotonic", lambda: self.now)
        monkeypatch.setattr(repoint.time, "sleep", self.advance)

    def advance(self, seconds):
        self.now += seconds

    def context(self):
        clock = self

        class Context:
            def get_remaining_time_in_millis(self):
                return int((clock.total - (clock.now - clock.start)) * 1000)

        return Context()


class ParameterNotFound(Exception):
    pass


class ParameterAlreadyExists(Exception):
    pass


class FakeSsm:
    class exceptions:
        ParameterNotFound = ParameterNotFound
        ParameterAlreadyExists = ParameterAlreadyExists

    def __init__(self, values):
        self.values = dict(values)
        self.puts = []

    def get_parameter(self, Name):
        if Name not in self.values:
            raise ParameterNotFound()
        return {"Parameter": {"Value": self.values[Name]}}

    def put_parameter(self, Name, Value, Type, Overwrite):
        assert Type == "String"
        if not Overwrite and Name in self.values:
            raise ParameterAlreadyExists()
        self.values[Name] = Value
        if Name not in (LOCK, PENDING):
            self.puts.append((Name, Value))

    def delete_parameter(self, Name):
        if Name not in self.values:
            raise ParameterNotFound()
        del self.values[Name]


class FakeCloudFront:
    class exceptions:
        CannotDeleteEntityWhileInUse = type(
            "CannotDeleteEntityWhileInUse", (Exception,), {}
        )
        IllegalDelete = type("IllegalDelete", (Exception,), {})
        EntityNotFound = type("EntityNotFound", (Exception,), {})
        InvalidIfMatchVersion = type("InvalidIfMatchVersion", (Exception,), {})
        PreconditionFailed = type("PreconditionFailed", (Exception,), {})

    def __init__(self, web_id, api_id, arn, instance=INSTANCE, domain=DNS):
        self.config = {
            "Origins": {
                "Items": [
                    {
                        "Id": "demo",
                        "DomainName": domain,
                        "VpcOriginConfig": {"VpcOriginId": web_id},
                    },
                    {
                        "Id": "demo-api",
                        "DomainName": domain,
                        "VpcOriginConfig": {"VpcOriginId": api_id},
                    },
                ]
            }
        }
        self.origins = {
            vid: {"Name": name, "Arn": arn, "Status": "Deployed"}
            for vid, name in (
                (web_id, f"demo-{instance}"),
                (api_id, f"demo-{instance}-api"),
            )
        }
        self.updates = 0
        self.modified = {}
        self.vanished = set()

    def get_distribution_config(self, Id):
        return {"DistributionConfig": copy.deepcopy(self.config), "ETag": "e"}

    def update_distribution(self, Id, IfMatch, DistributionConfig):
        self.config = DistributionConfig
        self.updates += 1

    def get_distribution(self, Id):
        return {"Distribution": {"Status": "Deployed"}}

    def get_vpc_origin(self, Id):
        if Id in self.vanished:
            raise self.exceptions.EntityNotFound()
        o = self.origins[Id]
        return {
            "ETag": "e",
            "VpcOrigin": {
                "Status": o["Status"],
                "VpcOriginEndpointConfig": {"Name": o["Name"], "Arn": o["Arn"]},
            },
        }

    def create_vpc_origin(self, VpcOriginEndpointConfig):
        vid = "vo_new_" + VpcOriginEndpointConfig["Name"]
        self.origins[vid] = {
            "Name": VpcOriginEndpointConfig["Name"],
            "Arn": VpcOriginEndpointConfig["Arn"],
            "Status": "Deployed",
        }
        return {"VpcOrigin": {"Id": vid}}

    def list_vpc_origins(self, **kwargs):
        long_ago = datetime.datetime(2020, 1, 1, tzinfo=datetime.UTC)
        items = [
            {
                "Id": vid,
                "Name": o["Name"],
                "LastModifiedTime": self.modified.get(vid, long_ago),
            }
            for vid, o in self.origins.items()
        ]
        return {"VpcOriginList": {"Items": items}}

    def delete_vpc_origin(self, Id, IfMatch):
        del self.origins[Id]


def install(monkeypatch, repoint, cloudfront, ssm):
    monkeypatch.setattr(repoint, "cloudfront", cloudfront)
    monkeypatch.setattr(repoint, "ssm", ssm)
    monkeypatch.setattr(
        repoint,
        "_running_instance",
        lambda: {"InstanceId": INSTANCE, "PrivateDnsName": DNS},
    )


WEB = "/demo/edge/vpc-origin/web"
API = "/demo/edge/vpc-origin/api"
LOCK = "/demo/edge/repoint-lock"
PENDING = "/demo/edge/repoint-pending"


def test_publishes_new_ids_after_repoint(monkeypatch, repoint):
    cloudfront = FakeCloudFront(
        "vo_old_web",
        "vo_old_api",
        "arn:aws:ec2:us-east-1:123456789012:instance/i-0old",
        instance="i-0old",
        domain="ip-10-20-0-198.ec2.internal",
    )
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    install(monkeypatch, repoint, cloudfront, ssm)

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert ssm.values == {
        WEB: "vo_new_demo-i-0abc",
        API: "vo_new_demo-i-0abc-api",
    }
    assert origin_domains(cloudfront) == [DNS, DNS]


def origin_domains(cloudfront):
    return [o["DomainName"] for o in cloudfront.config["Origins"]["Items"]]


def test_fast_path_rewrites_a_stale_domain_name(monkeypatch, repoint):
    cloudfront = FakeCloudFront(
        "vo_web", "vo_api", ARN, domain="ip-10-20-0-198.ec2.internal"
    )
    install(monkeypatch, repoint, cloudfront, FakeSsm({}))

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert origin_domains(cloudfront) == [DNS, DNS]
    assert [
        o["VpcOriginConfig"]["VpcOriginId"]
        for o in cloudfront.config["Origins"]["Items"]
    ] == ["vo_web", "vo_api"]


def test_unchanged_path_syncs_differing_and_skips_missing_parameters(
    monkeypatch, repoint
):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    ssm = FakeSsm({WEB: "vo_stale"})
    install(monkeypatch, repoint, cloudfront, ssm)

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 0
    assert ssm.values == {WEB: "vo_web"}


def test_unchanged_path_skips_matching_parameters(monkeypatch, repoint):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    ssm = FakeSsm({WEB: "vo_web", API: "vo_api"})
    install(monkeypatch, repoint, cloudfront, ssm)

    repoint.handler({}, FakeContext())

    assert ssm.puts == []


def leaked_origin(cloudfront, vid, modified=None):
    cloudfront.origins[vid] = {
        "Name": "demo-i-0leak",
        "Arn": ARN,
        "Status": "Deployed",
    }
    if modified is not None:
        cloudfront.modified[vid] = modified


def test_sweep_deletes_an_old_unreferenced_origin(monkeypatch, repoint):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    leaked_origin(cloudfront, "vo_leak")
    install(monkeypatch, repoint, cloudfront, FakeSsm({}))

    repoint.handler({}, FakeContext())

    assert "vo_leak" not in cloudfront.origins


def test_sweep_spares_an_origin_a_concurrent_run_may_still_attach(monkeypatch, repoint):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    just_now = datetime.datetime.now(datetime.UTC)
    leaked_origin(cloudfront, "vo_fresh", modified=just_now)
    install(monkeypatch, repoint, cloudfront, FakeSsm({}))

    repoint.handler({}, FakeContext())

    assert "vo_fresh" in cloudfront.origins


@pytest.mark.parametrize("error", ["EntityNotFound", "InvalidIfMatchVersion"])
def test_sweep_tolerates_an_origin_deleted_underneath_it(monkeypatch, repoint, error):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    leaked_origin(cloudfront, "vo_gone")
    leaked_origin(cloudfront, "vo_other")
    raised = getattr(cloudfront.exceptions, error)

    def racing_delete(Id, IfMatch):
        if Id == "vo_gone":
            raise raised()
        del cloudfront.origins[Id]

    cloudfront.delete_vpc_origin = racing_delete
    install(monkeypatch, repoint, cloudfront, FakeSsm({}))

    repoint.handler({}, FakeContext())

    assert "vo_other" not in cloudfront.origins


def test_sweep_tolerates_an_origin_that_vanishes_before_its_etag_read(
    monkeypatch, repoint
):
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    leaked_origin(cloudfront, "vo_gone")
    cloudfront.vanished.add("vo_gone")
    install(monkeypatch, repoint, cloudfront, FakeSsm({}))

    repoint.handler({}, FakeContext())


def lambda_timeout():
    tf = pathlib.Path(__file__).parent.parent.joinpath("repoint_lambda.tf").read_text()
    return int(re.search(r"^\s*timeout\s*=\s*(\d+)", tf, re.MULTILINE).group(1))


def test_one_full_pass_fits_in_the_lambda_timeout(repoint):
    worst_case = (
        repoint.INSTANCE_LOOKUP_SECONDS
        + repoint.pass_worst_case_seconds(len(repoint.ROLES))
        + repoint.RELEASE_MARGIN_SECONDS
    )

    assert worst_case < lambda_timeout()


def test_instance_without_a_private_dns_name_still_repoints_and_keeps_domains(
    monkeypatch, repoint
):
    cloudfront = FakeCloudFront(
        "vo_old_web",
        "vo_old_api",
        "arn:aws:ec2:us-east-1:123456789012:instance/i-0old",
        instance="i-0old",
        domain="ip-10-20-0-198.ec2.internal",
    )
    install(
        monkeypatch,
        repoint,
        cloudfront,
        FakeSsm({WEB: "vo_old_web", API: "vo_old_api"}),
    )
    monkeypatch.setattr(
        repoint,
        "_running_instance",
        lambda: {"InstanceId": INSTANCE, "PrivateDnsName": ""},
    )

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert origin_domains(cloudfront) == ["ip-10-20-0-198.ec2.internal"] * 2
    assert [
        o["VpcOriginConfig"]["VpcOriginId"]
        for o in cloudfront.config["Origins"]["Items"]
    ] == ["vo_new_demo-i-0abc", "vo_new_demo-i-0abc-api"]


def replacement(monkeypatch, repoint, ssm):
    cloudfront = FakeCloudFront(
        "vo_old_web",
        "vo_old_api",
        "arn:aws:ec2:us-east-1:123456789012:instance/i-0old",
        instance="i-0old",
        domain="ip-10-20-0-198.ec2.internal",
    )
    install(monkeypatch, repoint, cloudfront, ssm)
    return cloudfront


def held_until(seconds_from_now):
    return f"{time.time() + seconds_from_now:.0f} someone-else"


def test_overlapping_invocations_update_the_distribution_once(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    create = cloudfront.create_vpc_origin
    overlapping = []
    firing = []

    def create_while_a_tick_fires(VpcOriginEndpointConfig):
        # The next scheduled invocation starts while this one waits on CloudFront.
        if not firing:
            firing.append(True)
            overlapping.append(repoint.handler({}, FakeContext()))
            firing.clear()
        return create(VpcOriginEndpointConfig)

    cloudfront.create_vpc_origin = create_while_a_tick_fires

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert overlapping == [None, None]
    assert LOCK not in ssm.values
    assert PENDING not in ssm.values


def test_event_during_a_run_gets_exactly_one_more_pass(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    passes = []
    reconcile = repoint._reconcile
    monkeypatch.setattr(
        repoint,
        "_reconcile",
        lambda deadline: (passes.append(1), reconcile(deadline))[1],
    )
    create = cloudfront.create_vpc_origin
    fired = []

    def create_while_an_event_fires(VpcOriginEndpointConfig):
        if not fired:
            fired.append(True)
            repoint.handler({}, FakeContext())
        return create(VpcOriginEndpointConfig)

    cloudfront.create_vpc_origin = create_while_an_event_fires

    repoint.handler({}, FakeContext())

    assert len(passes) == 2
    assert cloudfront.updates == 1


def test_a_run_nobody_interrupted_makes_one_pass(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    replacement(monkeypatch, repoint, ssm)
    passes = []
    reconcile = repoint._reconcile
    monkeypatch.setattr(
        repoint,
        "_reconcile",
        lambda deadline: (passes.append(1), reconcile(deadline))[1],
    )

    repoint.handler({}, FakeContext())

    assert len(passes) == 1


def test_invocation_exits_while_another_holds_the_lock(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api", LOCK: held_until(60)})
    cloudfront = replacement(monkeypatch, repoint, ssm)

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 0
    assert ssm.values[LOCK].endswith("someone-else")
    assert PENDING in ssm.values


def test_invocation_takes_over_an_expired_lock(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api", LOCK: held_until(-1)})
    cloudfront = replacement(monkeypatch, repoint, ssm)

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert LOCK not in ssm.values


def test_a_malformed_lock_value_counts_as_expired(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api", LOCK: "not-a-number"})
    cloudfront = replacement(monkeypatch, repoint, ssm)

    repoint.handler({}, FakeContext())

    assert cloudfront.updates == 1
    assert LOCK not in ssm.values


def test_lock_is_released_when_the_run_fails(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)

    def fail(**kwargs):
        raise RuntimeError("boom")

    cloudfront.update_distribution = fail

    with pytest.raises(RuntimeError):
        repoint.handler({}, FakeContext())

    assert LOCK not in ssm.values


def test_lock_is_released_without_a_running_instance(monkeypatch, repoint):
    ssm = FakeSsm({})
    install(monkeypatch, repoint, FakeCloudFront("a", "b", ARN), ssm)
    monkeypatch.setattr(repoint, "_running_instance", lambda: None)

    repoint.handler({}, FakeContext())

    assert LOCK not in ssm.values


def test_lock_outlives_the_lambda_timeout(repoint):
    assert repoint.LOCK_TTL_SECONDS > lambda_timeout()
    assert repoint.SWEEP_GRACE_SECONDS > lambda_timeout()


RUNNING_EVENT = {
    "source": "aws.ec2",
    "detail-type": "EC2 Instance State-change Notification",
    "detail": {"instance-id": INSTANCE, "state": "running"},
}


def lookups(monkeypatch, repoint, results):
    """Replace the instance lookup with `results`, the last repeating."""
    calls = []

    def lookup():
        calls.append(1)
        return results[min(len(calls), len(results)) - 1]

    monkeypatch.setattr(repoint, "_running_instance", lookup)
    monkeypatch.setattr(repoint.time, "sleep", lambda seconds: None)
    return calls


def test_event_whose_instance_appears_late_makes_one_repoint(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    instance = {"InstanceId": INSTANCE, "PrivateDnsName": DNS}
    calls = lookups(monkeypatch, repoint, [None, None, instance])

    repoint.handler(RUNNING_EVENT, FakeContext())

    assert cloudfront.updates == 1
    assert len(calls) >= 3
    assert LOCK not in ssm.values


def test_event_with_no_instance_gives_up_after_the_bound(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    calls = lookups(monkeypatch, repoint, [None])

    repoint.handler(RUNNING_EVENT, FakeContext())

    attempts = (
        repoint.INSTANCE_LOOKUP_SECONDS // repoint.INSTANCE_LOOKUP_INTERVAL_SECONDS
    )
    assert len(calls) == attempts + 1
    assert cloudfront.updates == 0
    assert ssm.puts == []
    assert LOCK not in ssm.values


def test_poll_without_an_instance_does_not_wait(monkeypatch, repoint):
    ssm = FakeSsm({})
    replacement(monkeypatch, repoint, ssm)
    calls = lookups(monkeypatch, repoint, [None])

    repoint.handler({"source": "aws.events"}, FakeContext())

    assert len(calls) == 1


def pending_run(monkeypatch, repoint, ssm):
    """A run that finds the pending mark its own pass should consume."""
    ssm.values[PENDING] = "set"
    cloudfront = FakeCloudFront("vo_web", "vo_api", ARN)
    install(monkeypatch, repoint, cloudfront, ssm)
    return cloudfront


def test_short_remaining_time_skips_the_pending_pass_and_keeps_the_mark(
    monkeypatch, repoint
):
    ssm = FakeSsm({})
    pending_run(monkeypatch, repoint, ssm)
    passes = []
    reconcile = repoint._reconcile
    monkeypatch.setattr(
        repoint,
        "_reconcile",
        lambda deadline: (passes.append(1), reconcile(deadline))[1],
    )
    worst = repoint.pass_worst_case_seconds(2)

    repoint.handler(
        {}, FakeContext((worst + repoint.RELEASE_MARGIN_SECONDS - 1) * 1000)
    )

    assert len(passes) == 1
    assert PENDING in ssm.values
    assert LOCK not in ssm.values


def test_enough_remaining_time_makes_the_pending_pass(monkeypatch, repoint):
    ssm = FakeSsm({})
    pending_run(monkeypatch, repoint, ssm)
    passes = []
    reconcile = repoint._reconcile
    monkeypatch.setattr(
        repoint,
        "_reconcile",
        lambda deadline: (passes.append(1), reconcile(deadline))[1],
    )

    repoint.handler({}, FakeContext(900_000))

    assert len(passes) == 2
    assert PENDING not in ssm.values


def test_a_secondary_that_no_longer_fits_is_skipped_and_the_primary_lands(
    monkeypatch, repoint, capsys
):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    clock = Clock(monkeypatch, repoint, total_seconds=700)
    create = cloudfront.create_vpc_origin

    def slow_create(VpcOriginEndpointConfig):
        clock.advance(200)
        return create(VpcOriginEndpointConfig)

    cloudfront.create_vpc_origin = slow_create

    repoint.handler({}, clock.context())

    ids = [
        o["VpcOriginConfig"]["VpcOriginId"]
        for o in cloudfront.config["Origins"]["Items"]
    ]
    assert ids == ["vo_new_demo-i-0abc", "vo_old_api"]
    assert cloudfront.updates == 1
    assert ssm.values[WEB] == "vo_new_demo-i-0abc"
    assert ssm.values[API] == "vo_old_api"
    assert "budget-deferred" in capsys.readouterr().out
    assert LOCK not in ssm.values


def test_a_pass_that_cannot_fit_creates_nothing_and_releases_the_lock(
    monkeypatch, repoint
):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)

    repoint.handler({}, FakeContext(100_000))

    assert set(cloudfront.origins) == {"vo_old_web", "vo_old_api"}
    assert ssm.values == {WEB: "vo_old_web", API: "vo_old_api"}
    assert LOCK not in ssm.values


def test_instance_wait_is_capped_by_what_a_pass_needs(monkeypatch, repoint):
    ssm = FakeSsm({})
    replacement(monkeypatch, repoint, ssm)
    calls = lookups(monkeypatch, repoint, [None])
    spare = 22
    remaining = (
        repoint.pass_worst_case_seconds(2) + repoint.RELEASE_MARGIN_SECONDS + spare
    )

    repoint.handler(RUNNING_EVENT, FakeContext(remaining * 1000))

    attempts = spare // repoint.INSTANCE_LOOKUP_INTERVAL_SECONDS
    assert len(calls) == attempts + 1
    assert LOCK not in ssm.values


def test_a_distribution_update_is_never_cut_short_by_the_budget(monkeypatch, repoint):
    ssm = FakeSsm({WEB: "vo_old_web", API: "vo_old_api"})
    cloudfront = replacement(monkeypatch, repoint, ssm)
    clock = Clock(monkeypatch, repoint, total_seconds=900)
    create = cloudfront.create_vpc_origin

    def slow_create(VpcOriginEndpointConfig):
        clock.advance(repoint.VPC_ORIGIN_DEPLOY_BUDGET_SECONDS)
        return create(VpcOriginEndpointConfig)

    cloudfront.create_vpc_origin = slow_create

    repoint.handler({}, clock.context())

    assert cloudfront.updates == 1
    assert LOCK not in ssm.values
