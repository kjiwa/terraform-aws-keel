import copy

import memory_floor
import pytest

ASG = "docs"
LOWER = 1024
UPPER = 8192


def policy(floor=1024, count=2):
    spec = {"LaunchTemplateId": "lt-1", "LaunchTemplateName": "docs", "Version": "3"}
    return {
        "LaunchTemplate": {
            "LaunchTemplateSpecification": dict(spec),
            "Overrides": [
                {
                    "InstanceRequirements": {
                        "VCpuCount": {"Min": 1},
                        "MemoryMiB": {"Min": floor, "Max": 16384},
                    },
                    "LaunchTemplateSpecification": dict(spec),
                }
                for _ in range(count)
            ],
        },
        "InstancesDistribution": {
            "OnDemandBaseCapacity": 0,
            "SpotAllocationStrategy": "price-capacity-optimized",
        },
    }


class FakeAutoScaling:
    def __init__(self, groups, update_error=None):
        self.groups = groups
        self.update_error = update_error
        self.describes = []
        self.updates = []

    def describe_auto_scaling_groups(self, AutoScalingGroupNames):
        self.describes.append(AutoScalingGroupNames)
        return {"AutoScalingGroups": self.groups}

    def update_auto_scaling_group(self, **kwargs):
        if self.update_error:
            raise self.update_error
        self.updates.append(kwargs)


def group(mixed):
    return [{"AutoScalingGroupName": ASG, "MixedInstancesPolicy": mixed}]


def call(autoscaling, event):
    return memory_floor.run(ASG, LOWER, UPPER, autoscaling, event)


@pytest.mark.parametrize(
    "event",
    [
        {},
        {"floor": None},
        {"floor": True},
        {"floor": 2048.0},
        {"floor": "2048"},
        {"floor": 1536},
        {"floor": 0},
        {"floor": 512},
        {"floor": 16384},
    ],
)
def test_rejects_a_floor_that_is_not_a_bounded_power_of_two(event):
    autoscaling = FakeAutoScaling(group(policy()))

    with pytest.raises(ValueError):
        call(autoscaling, event)

    assert autoscaling.describes == []
    assert autoscaling.updates == []


def test_an_equal_floor_changes_nothing():
    autoscaling = FakeAutoScaling(group(policy(floor=2048)))

    assert call(autoscaling, {"floor": 2048}) == {
        "previous": 2048,
        "floor": 2048,
        "changed": False,
    }
    assert autoscaling.describes == [[ASG]]
    assert autoscaling.updates == []


def test_update_sets_the_floor_on_every_override_and_keeps_the_rest():
    current = policy(floor=1024)
    autoscaling = FakeAutoScaling(group(copy.deepcopy(current)))

    assert call(autoscaling, {"floor": 2048}) == {
        "previous": 1024,
        "floor": 2048,
        "changed": True,
    }

    expected = policy(floor=2048)
    expected["LaunchTemplate"]["LaunchTemplateSpecification"].pop("LaunchTemplateName")
    for override in expected["LaunchTemplate"]["Overrides"]:
        override["LaunchTemplateSpecification"].pop("LaunchTemplateName")
    assert autoscaling.updates == [
        {"AutoScalingGroupName": ASG, "MixedInstancesPolicy": expected}
    ]


def test_update_does_not_mutate_the_described_policy():
    described = policy(floor=1024)
    snapshot = copy.deepcopy(described)
    autoscaling = FakeAutoScaling(group(described))

    call(autoscaling, {"floor": 2048})

    assert described == snapshot


def test_update_tolerates_overrides_without_a_template_specification():
    described = policy(floor=1024)
    for override in described["LaunchTemplate"]["Overrides"]:
        del override["LaunchTemplateSpecification"]
    autoscaling = FakeAutoScaling(group(described))

    call(autoscaling, {"floor": 4096})

    sent = autoscaling.updates[0]["MixedInstancesPolicy"]["LaunchTemplate"]
    assert [
        o["InstanceRequirements"]["MemoryMiB"]["Min"] for o in sent["Overrides"]
    ] == [4096, 4096]


def test_disagreeing_overrides_raise_without_an_update():
    mixed = policy(floor=1024)
    mixed["LaunchTemplate"]["Overrides"][1]["InstanceRequirements"]["MemoryMiB"][
        "Min"
    ] = 2048
    autoscaling = FakeAutoScaling(group(mixed))

    with pytest.raises(RuntimeError, match="share one memory floor"):
        call(autoscaling, {"floor": 4096})

    assert autoscaling.updates == []


def test_overrides_without_a_floor_raise():
    mixed = policy()
    mixed["LaunchTemplate"]["Overrides"] = [{"InstanceType": "t3.micro"}]
    autoscaling = FakeAutoScaling(group(mixed))

    with pytest.raises(RuntimeError, match="share one memory floor"):
        call(autoscaling, {"floor": 2048})


def test_a_missing_group_raises():
    with pytest.raises(RuntimeError, match="does not exist"):
        call(FakeAutoScaling([]), {"floor": 2048})


def test_a_group_without_a_mixed_instances_policy_raises():
    with pytest.raises(RuntimeError, match="no mixed instances policy"):
        call(FakeAutoScaling([{"AutoScalingGroupName": ASG}]), {"floor": 2048})


def test_an_update_error_propagates():
    autoscaling = FakeAutoScaling(
        group(policy()), update_error=RuntimeError("AccessDenied")
    )

    with pytest.raises(RuntimeError, match="AccessDenied"):
        call(autoscaling, {"floor": 2048})
