"""Moves an Auto Scaling group's memory floor on demand.

The floor is the MemoryMiB.Min of every override of the group's mixed
instances policy. AWS refuses UpdateAutoScalingGroup from a caller that cannot
also launch from the template and pass its role, so an instance invokes this
function instead of holding those permissions. Event: {"floor": MIB}.
"""

import copy
import json
import os

# botocore's defaults (60 s connect, 60 s read) let one stalled call outlast the function's 60 s timeout.
BOTO_TIMEOUTS = {
    "connect_timeout": 3,
    "read_timeout": 8,
    "retries": {"max_attempts": 2, "mode": "standard"},
}


def _validate_floor(event, lower, upper):
    floor = event.get("floor") if isinstance(event, dict) else None
    if isinstance(floor, bool) or not isinstance(floor, int):
        raise ValueError(f"floor must be an integer, got {floor!r}")
    if floor <= 0 or floor & (floor - 1):
        raise ValueError(f"floor {floor} is not a power of two")
    if not lower <= floor <= upper:
        raise ValueError(f"floor {floor} is outside [{lower}, {upper}]")
    return floor


def _read_policy(autoscaling, asg_name):
    groups = autoscaling.describe_auto_scaling_groups(AutoScalingGroupNames=[asg_name])[
        "AutoScalingGroups"
    ]
    if not groups:
        raise RuntimeError(f"Auto Scaling group {asg_name} does not exist")
    policy = groups[0].get("MixedInstancesPolicy")
    if not policy:
        raise RuntimeError(
            f"Auto Scaling group {asg_name} has no mixed instances policy"
        )
    return policy


def _current_floor(policy):
    overrides = policy["LaunchTemplate"].get("Overrides", [])
    floors = {
        override.get("InstanceRequirements", {}).get("MemoryMiB", {}).get("Min")
        for override in overrides
    }
    if not overrides or None in floors or len(floors) != 1:
        raise RuntimeError(
            f"overrides do not share one memory floor: {sorted(map(str, floors))}"
        )
    return floors.pop()


def _policy_with_floor(policy, floor):
    updated = copy.deepcopy(policy)
    template = updated["LaunchTemplate"]
    # Describe returns both the id and the name; update accepts only one.
    template["LaunchTemplateSpecification"].pop("LaunchTemplateName", None)
    for override in template["Overrides"]:
        override.get("LaunchTemplateSpecification", {}).pop("LaunchTemplateName", None)
        override["InstanceRequirements"]["MemoryMiB"]["Min"] = floor
    return updated


def run(asg_name, lower, upper, autoscaling, event):
    floor = _validate_floor(event, lower, upper)
    policy = _read_policy(autoscaling, asg_name)
    previous = _current_floor(policy)
    if previous == floor:
        return {"previous": previous, "floor": floor, "changed": False}
    autoscaling.update_auto_scaling_group(
        AutoScalingGroupName=asg_name,
        MixedInstancesPolicy=_policy_with_floor(policy, floor),
    )
    return {"previous": previous, "floor": floor, "changed": True}


def handler(event, context):
    import boto3
    from botocore.config import Config as BotoConfig

    result = run(
        os.environ["ASG_NAME"],
        int(os.environ["MEMORY_MIB_MIN"]),
        int(os.environ["MEMORY_MIB_MAX"]),
        boto3.client("autoscaling", config=BotoConfig(**BOTO_TIMEOUTS)),
        event,
    )
    print(json.dumps(result))
    return result
