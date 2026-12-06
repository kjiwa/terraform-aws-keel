"""Reconciles a CloudFront distribution's VPC origins against an ASG's running instance.

The instance runs in an ASG of 1, so its ARN changes on every replacement --
and unlike an EIP, a VPC origin has no mechanism of its own for following a
replacement instance. This is the zero-IPv4 stand-in for the EIP
re-association a user_data script would do if the instance still had a public
IP to reassign.

Triggered by the instance's running event for a fast repoint, and by a
schedule that self-heals from any failure the event run left behind: a
one-shot event handler alone would leave the distribution stuck on a dead
origin until the next instance replacement. Each run is cheap when nothing has
changed (a handful of read-only calls).

Runs are serialized by a lock (see _acquire_lock): a run takes minutes, so
without it every trigger that fires meanwhile repeats the same repoint and
races it on UpdateDistribution (PreconditionFailed). A trigger that finds the
lock held leaves a pending mark and exits; the holder makes one more pass
before releasing when the time left allows, and the schedule covers anything
else.

CloudFront's UpdateVpcOrigin refuses to change a VPC origin's target ARN
while any distribution still references that origin
(CannotUpdateEntityWhileInUse), so this can't edit an existing VPC origin in
place. Instead, when a role's target has changed, it creates a new VPC
origin pointed at the new instance, repoints the distribution at it, waits
for that to deploy, then deletes the old one -- the same create-before-destroy
shape vpc_origin.tf uses for a full VPC-origin replacement, run out of band
by this Lambda instead of by Terraform.

After every distribution update, and on the unchanged path when they differ,
the live VPC origin id of each role is published to the SSM parameter named in
ROLES. Terraform's distribution reads those parameters, so it never reverts an
origin this Lambda moved.

CreateVpcOrigin also authorizes the caller against the origin's target
itself, requiring ec2:DescribeInstances, ec2:DescribeInternetGateways,
elasticloadbalancing:DescribeLoadBalancers, and
elasticloadbalancing:DescribeListeners in addition to the cloudfront:*
actions -- true even for an EC2-instance target, not just an ALB/NLB one.
Missing any of these produces a bare AccessDenied with no other symptom (see
repoint_lambda.tf's IAM policy).

--- Several origins, one instance ---

The instance may back several VPC origins against the same ARN (one per
port). Each is a role in ROLES, matched to the distribution's origins by
Origin.Id, not by port or position.

Exactly one role is primary. The primary is the load-bearing path: a failed
repoint there makes the site unreachable. A secondary going stale only shows
old data for a while. That asymmetry drives two rules, both enforced in
_repoint_role and _repoint_all:

  1. A failure repointing a secondary (create error, deploy timeout, whatever)
     is caught, logged, and never allowed to abort or delay the primary's
     repoint or the distribution update that carries it.
  2. VPC origins are capped at 25 per account (a hard AWS quota), and every
     role spends one per instance plus short-lived duplicates mid-repoint.
     If the sweep below ever missed a leaked origin, repeated replacements
     would accumulate origins toward that ceiling -- and once hit,
     CreateVpcOrigin fails outright, which would stop the primary from
     following a replacement. So only secondaries check remaining quota
     before creating; the primary always attempts, unconditionally, for
     whatever quota is left. See VPC_ORIGIN_QUOTA_SAFEGUARD.

It never touches a VPC origin this Lambda didn't create itself: only names
starting with "<NAME>-i-" (every generated name takes this form -- see
_new_origin_name) are swept. Terraform's tracked VPC origins only seed the SSM
parameters, then sit unreferenced and free after each origin's first repoint.

--- Runtime budget ---

The Lambda is killed at its timeout and a killed run leaves the lock held, so
the run keeps its own deadline (taken from the context at entry) and decides
before each step whether the step's worst case fits. A step that does not fit
is skipped and left for the next scheduled tick. Nothing is ever cut short
halfway: a CloudFront update starts only when it can finish, and the lock is
released before the deadline on every exit path.
"""

import datetime
import json
import os
import time
import uuid

import boto3

NAME = os.environ["NAME"]
REGION = os.environ["REGION"]
ACCOUNT_ID = os.environ["ACCOUNT_ID"]
PARTITION = os.environ.get("PARTITION", "aws")
DISTRIBUTION_ID = os.environ["DISTRIBUTION_ID"]
ASG_NAME = os.environ["ASG_NAME"]
LOCK_PARAMETER = os.environ["LOCK_PARAMETER"]
# Set by a run that finds the lock held, so the holder makes one more pass
# before releasing: the event that run carried (a replacement entering
# running) may have arrived after the holder looked at the instance.
PENDING_PARAMETER = os.environ["PENDING_PARAMETER"]
ROLES = tuple(json.loads(os.environ["ROLES"]))
PRIMARY_ROLE = next(role for role in ROLES if role["primary"])
SECONDARY_ROLES = tuple(role for role in ROLES if not role["primary"])

# --- Runtime budget -----------------------------------------------------------
#
# The Lambda's timeout is 900 s (repoint_lambda.tf; test_repoint.py reads it
# from there). CloudFront's own deploy times dominate: a VPC origin took ~2
# minutes to reach Deployed in practice, AWS documents 15 minutes as the worst
# case, and a wait that gives up leaves the created origin for the next tick to
# find by name.
#
# Worst case of one reconcile pass with R roles:
#   R * VPC_ORIGIN_DEPLOY_BUDGET_SECONDS      (one create-and-wait per role)
#   + DISTRIBUTION_DEPLOY_BUDGET_SECONDS      (one update-and-wait)
#   + PASS_OVERHEAD_SECONDS                   (reads, publish, sweep)
# For two roles: 2*270 + 240 + 15 = 795. Adding the longest instance wait and
# the release margin: 60 + 795 + 10 = 865, under 900. The instance wait is
# also capped at run time by what the pass and the margin leave, so a run with
# more roles still never starts a step it cannot finish.
VPC_ORIGIN_DEPLOY_BUDGET_SECONDS = 270
DISTRIBUTION_DEPLOY_BUDGET_SECONDS = 240
PASS_OVERHEAD_SECONDS = 15
INSTANCE_LOOKUP_SECONDS = 60
RELEASE_MARGIN_SECONDS = 10
POLL_INTERVAL_SECONDS = 5

# The running event can fire before the instance shows in DescribeInstances,
# so an event-triggered run looks again for up to INSTANCE_LOOKUP_SECONDS
# instead of giving up.
INSTANCE_LOOKUP_INTERVAL_SECONDS = 5

# Longer than the Lambda's timeout (repoint_lambda.tf; test_repoint.py asserts
# it), so a held lock always belongs to a live run or a dead one, and a dead
# run's lock expires on its own.
LOCK_TTL_SECONDS = 960

# An unreferenced origin younger than this may belong to a concurrent run
# that has not attached it yet, so the sweep leaves it alone. Exceeds the
# Lambda's timeout, the longest a run can hold one.
SWEEP_GRACE_SECONDS = 960

# 20 leaves five slots of headroom under the 25-per-account quota for the
# create-before-delete overlap of every role across a single tick.
VPC_ORIGIN_QUOTA_SAFEGUARD = 20

cloudfront = boto3.client("cloudfront")
ec2 = boto3.client("ec2")
ssm = boto3.client("ssm")


def _monotonic():
    return time.monotonic()


def _remaining_seconds(deadline):
    return deadline - _monotonic()


def pass_worst_case_seconds(role_count):
    return (
        role_count * VPC_ORIGIN_DEPLOY_BUDGET_SECONDS
        + DISTRIBUTION_DEPLOY_BUDGET_SECONDS
        + PASS_OVERHEAD_SECONDS
    )


def _origin_step_fits(deadline):
    """Whether a VPC origin create-and-wait, then the distribution update and
    its wait, still fit before the deadline."""
    needed = (
        VPC_ORIGIN_DEPLOY_BUDGET_SECONDS
        + DISTRIBUTION_DEPLOY_BUDGET_SECONDS
        + RELEASE_MARGIN_SECONDS
    )
    return _remaining_seconds(deadline) >= needed


def _pass_fits(deadline):
    needed = pass_worst_case_seconds(len(ROLES)) + RELEASE_MARGIN_SECONDS
    return _remaining_seconds(deadline) >= needed


def _wait_deployed(get_status, budget_seconds, deadline):
    """Poll until Deployed, for at most the budget and never past the deadline
    less the release margin. Waiting is read-only, so cutting it short is safe."""
    limit = min(budget_seconds, _remaining_seconds(deadline) - RELEASE_MARGIN_SECONDS)
    stop = _monotonic() + limit
    status = get_status()
    while status != "Deployed" and _monotonic() < stop:
        time.sleep(POLL_INTERVAL_SECONDS)
        status = get_status()
    return status


def _running_instance():
    # Newest launch wins if a replacement briefly leaves two instances running.
    pages = ec2.get_paginator("describe_instances").paginate(
        Filters=[
            {"Name": "tag:aws:autoscaling:groupName", "Values": [ASG_NAME]},
            {"Name": "instance-state-name", "Values": ["running"]},
        ]
    )
    instances = [
        i for page in pages for r in page["Reservations"] for i in r["Instances"]
    ]
    if not instances:
        return None
    return max(instances, key=lambda i: i["LaunchTime"])


def _list_vpc_origins():
    # No boto3 paginator exists for list_vpc_origins. IsTruncated/NextMarker
    # are documented as always present but come back absent (not merely
    # false/empty) on an untruncated response in practice, so check with
    # .get() rather than trust the documented shape.
    kwargs = {}
    while True:
        page = cloudfront.list_vpc_origins(**kwargs)
        yield from page["VpcOriginList"]["Items"]
        if not page["VpcOriginList"].get("IsTruncated"):
            return
        kwargs["Marker"] = page["VpcOriginList"]["NextMarker"]


def _find_vpc_origin_id_by_name(name):
    return next((i["Id"] for i in _list_vpc_origins() if i["Name"] == name), None)


def _count_vpc_origins():
    return sum(1 for _ in _list_vpc_origins())


def _new_origin_name(role, instance_id):
    return f"{NAME}-{instance_id}{role['name_suffix']}"


def _origin_by_id(distribution_config, origin_id):
    return next(
        (
            o
            for o in distribution_config["Origins"]["Items"]
            if o["Id"] == origin_id and "VpcOriginConfig" in o
        ),
        None,
    )


def _domain_name_stale(distribution_config, private_dns):
    origins = (_origin_by_id(distribution_config, r["origin_id"]) for r in ROLES)
    return bool(private_dns) and any(
        o is not None and o.get("DomainName") != private_dns for o in origins
    )


def _delete_leaked_origin(item):
    try:
        etag = cloudfront.get_vpc_origin(Id=item["Id"])["ETag"]
        cloudfront.delete_vpc_origin(Id=item["Id"], IfMatch=etag)
        print(
            json.dumps({"action": "swept-leaked-origin", "vpc_origin_id": item["Id"]})
        )
    except (
        cloudfront.exceptions.CannotDeleteEntityWhileInUse,
        cloudfront.exceptions.IllegalDelete,
        cloudfront.exceptions.EntityNotFound,
        cloudfront.exceptions.InvalidIfMatchVersion,
        cloudfront.exceptions.PreconditionFailed,
    ):
        pass


def _sweep_leaked_origins(keep_vpc_origin_ids):
    """Delete any per-instance origin (any role) the distribution no longer
    references.

    Called from every path through handler(), not just after a repoint: a
    delete attempt can lose to CannotDeleteEntityWhileInUse (the origin was
    still Deploying), EntityNotFound, InvalidIfMatchVersion or
    PreconditionFailed (a concurrent sweep got there first), or IllegalDelete
    (observed in production: overlapping invocations racing the same origin --
    one invocation's delete moves it out of a deletable state before a second,
    concurrent invocation's own delete attempt on the same id reaches
    CloudFront) or be skipped outright (repointed-pending-deploy), and the
    next tick may take the unchanged fast path indefinitely afterward.
    Sweeping unconditionally is what makes cleanup eventually consistent.
    """
    now = datetime.datetime.now(datetime.UTC)
    for item in _list_vpc_origins():
        if item["Id"] in keep_vpc_origin_ids or not item["Name"].startswith(
            f"{NAME}-i-"
        ):
            continue
        if (now - item["LastModifiedTime"]).total_seconds() < SWEEP_GRACE_SECONDS:
            continue
        _delete_leaked_origin(item)


def _log(action, **fields):
    print(json.dumps({"action": action, **fields}))


def _create_and_wait(role, current, new_arn, instance_id, deadline):
    new_name = _new_origin_name(role, instance_id)
    new_vpc_origin_id = _find_vpc_origin_id_by_name(new_name)
    if new_vpc_origin_id is None:
        new_config = dict(current["VpcOrigin"]["VpcOriginEndpointConfig"])
        new_config["Name"] = new_name
        new_config["Arn"] = new_arn
        created = cloudfront.create_vpc_origin(VpcOriginEndpointConfig=new_config)
        new_vpc_origin_id = created["VpcOrigin"]["Id"]

    status = _wait_deployed(
        lambda: cloudfront.get_vpc_origin(Id=new_vpc_origin_id)["VpcOrigin"]["Status"],
        VPC_ORIGIN_DEPLOY_BUDGET_SECONDS,
        deadline,
    )
    if status != "Deployed":
        raise TimeoutError(
            f"VPC origin {new_vpc_origin_id} did not reach Deployed (status={status})"
        )
    return new_vpc_origin_id


def _hold_reason(current_arn, target, allow_create, deadline):
    """None when the role should be repointed now. Otherwise the log tag for
    why it keeps its origin, or "" when it already targets the instance."""
    if current_arn == target["arn"]:
        return ""
    if not allow_create:
        return "quota-deferred"
    if not _origin_step_fits(deadline):
        return "budget-deferred"
    return None


def _repoint_role(role, dist_config, target, allow_create, deadline):
    """Reconcile one origin role against dist_config (read-only -- the
    caller applies the result to a freshly-fetched config before writing)
    and return the VPC origin id this role should end up referenced by, or
    None if this role's origin isn't present in dist_config at all.

    Never raises. Every failure -- a missing origin, an unreachable VPC
    origin, a failed create, a deploy timeout -- is caught, logged, and
    treated as "leave this role on whatever it already had", which is
    exactly what makes a secondary failure incapable of blocking the
    primary: see the module docstring.
    """
    origin = _origin_by_id(dist_config, role["origin_id"])
    if origin is None:
        _log("origin-missing", role=role["role"], origin_id=role["origin_id"])
        return None

    current_vpc_origin_id = origin["VpcOriginConfig"]["VpcOriginId"]
    try:
        current = cloudfront.get_vpc_origin(Id=current_vpc_origin_id)
        current_arn = current["VpcOrigin"]["VpcOriginEndpointConfig"]["Arn"]
    except Exception as exc:  # noqa: BLE001 -- see docstring: never raise out of here
        _log("get-vpc-origin-failed", role=role["role"], error=str(exc))
        return current_vpc_origin_id

    hold = _hold_reason(current_arn, target, allow_create, deadline)
    if hold is not None:
        if hold:
            _log(hold, role=role["role"], vpc_origin_id=current_vpc_origin_id)
        return current_vpc_origin_id

    try:
        new_vpc_origin_id = _create_and_wait(
            role, current, target["arn"], target["instance_id"], deadline
        )
    except Exception as exc:  # noqa: BLE001
        _log("repoint-failed", role=role["role"], error=str(exc))
        return current_vpc_origin_id

    _log(
        "repointed",
        role=role["role"],
        old_vpc_origin_id=current_vpc_origin_id,
        new_vpc_origin_id=new_vpc_origin_id,
        new_arn=target["arn"],
    )
    return new_vpc_origin_id


def _repoint_all(dist_config, target, deadline):
    """Primary first, unconditionally; secondaries only while quota and time
    allow."""
    primary_id = _repoint_role(PRIMARY_ROLE, dist_config, target, True, deadline)
    resolved = {PRIMARY_ROLE["role"]: primary_id}
    if SECONDARY_ROLES:
        allow_create = _count_vpc_origins() < VPC_ORIGIN_QUOTA_SAFEGUARD
        for role in SECONDARY_ROLES:
            resolved[role["role"]] = _repoint_role(
                role, dist_config, target, allow_create, deadline
            )
    return resolved


def _publish_vpc_origin_ids(resolved):
    for role in ROLES:
        vpc_origin_id = resolved[role["role"]]
        if vpc_origin_id is None:
            continue
        try:
            stored = ssm.get_parameter(Name=role["ssm_parameter"])["Parameter"]["Value"]
        except ssm.exceptions.ParameterNotFound:
            continue
        if stored != vpc_origin_id:
            ssm.put_parameter(
                Name=role["ssm_parameter"],
                Value=vpc_origin_id,
                Type="String",
                Overwrite=True,
            )
            _log("published-origin-id", role=role["role"], vpc_origin_id=vpc_origin_id)


def _lock_value():
    return f"{time.time() + LOCK_TTL_SECONDS:.0f} {uuid.uuid4().hex}"


def _lock_expired():
    try:
        held = ssm.get_parameter(Name=LOCK_PARAMETER)["Parameter"]["Value"]
    except ssm.exceptions.ParameterNotFound:
        return True
    try:
        return float(held.split()[0]) <= time.time()
    except (ValueError, IndexError):
        # A value nothing here wrote must not wedge every later run.
        return True


def _acquire_lock():
    """Return this run's lock value, or None if another run holds the lock.

    An SSM parameter has no conditional write other than Overwrite=False,
    which makes creating it atomic. Taking over an expired lock (a run that
    died holding it) is a last-writer-wins overwrite confirmed by reading it
    back; that race needs two runs to start after the same expiry, and a lost
    one only repeats the idempotent reconcile.
    """
    value = _lock_value()
    try:
        ssm.put_parameter(
            Name=LOCK_PARAMETER, Value=value, Type="String", Overwrite=False
        )
        return value
    except ssm.exceptions.ParameterAlreadyExists:
        pass
    if not _lock_expired():
        return None
    ssm.put_parameter(Name=LOCK_PARAMETER, Value=value, Type="String", Overwrite=True)
    held = ssm.get_parameter(Name=LOCK_PARAMETER)["Parameter"]["Value"]
    return value if held == value else None


def _release_lock(value):
    try:
        held = ssm.get_parameter(Name=LOCK_PARAMETER)["Parameter"]["Value"]
        if held == value:
            ssm.delete_parameter(Name=LOCK_PARAMETER)
    except ssm.exceptions.ParameterNotFound:
        pass


def _mark_pending():
    ssm.put_parameter(
        Name=PENDING_PARAMETER, Value=_lock_value(), Type="String", Overwrite=True
    )


def _take_pending():
    try:
        ssm.delete_parameter(Name=PENDING_PARAMETER)
    except ssm.exceptions.ParameterNotFound:
        return False
    return True


def _event_is_instance_running(event):
    return event.get("source") == "aws.ec2"


def _instance_wait_seconds(deadline):
    """The longest instance wait that still leaves a full pass and the margin."""
    left = (
        _remaining_seconds(deadline)
        - pass_worst_case_seconds(len(ROLES))
        - RELEASE_MARGIN_SECONDS
    )
    return max(0, min(INSTANCE_LOOKUP_SECONDS, left))


def _wait_for_instance(deadline):
    attempts = int(_instance_wait_seconds(deadline) // INSTANCE_LOOKUP_INTERVAL_SECONDS)
    for _ in range(attempts):
        if _running_instance() is not None:
            return
        time.sleep(INSTANCE_LOOKUP_INTERVAL_SECONDS)


def _pending_pass(deadline):
    """One more pass for an event that arrived mid-run, only when a whole pass
    fits; otherwise the mark stays for the next scheduled tick."""
    if not _pass_fits(deadline):
        _log("pending-deferred", remaining=int(_remaining_seconds(deadline)))
        return
    if _take_pending():
        _log("pending-pass")
        _reconcile(deadline)


def handler(event, context):
    deadline = _monotonic() + context.get_remaining_time_in_millis() / 1000
    if _event_is_instance_running(event):
        _wait_for_instance(deadline)
    lock = _acquire_lock()
    if lock is None:
        _mark_pending()
        _log("lock-held")
        return
    try:
        _reconcile(deadline)
        _pending_pass(deadline)
    finally:
        _release_lock(lock)


def _write_distribution(resolved, private_dns):
    # Re-fetch immediately before writing, and apply the resolved ids to
    # THIS fresh copy rather than the one read at the top: a role's own
    # create-and-wait can take minutes, and an overlapping run may have
    # already moved the distribution in the meantime.
    fresh = cloudfront.get_distribution_config(Id=DISTRIBUTION_ID)
    fresh_config = fresh["DistributionConfig"]
    for role in ROLES:
        fresh_origin = _origin_by_id(fresh_config, role["origin_id"])
        if fresh_origin is None:
            continue
        # Not used for routing, but Terraform manages it from the instance's
        # private DNS name; leaving it stale makes every replacement a plan
        # diff. Written for every role so a skipped role cannot keep the fast
        # path from applying.
        if private_dns:
            fresh_origin["DomainName"] = private_dns
        vpc_origin_id = resolved[role["role"]]
        if vpc_origin_id is not None:
            fresh_origin["VpcOriginConfig"]["VpcOriginId"] = vpc_origin_id

    cloudfront.update_distribution(
        Id=DISTRIBUTION_ID, IfMatch=fresh["ETag"], DistributionConfig=fresh_config
    )


def _reconcile(deadline):
    instance = _running_instance()
    if instance is None:
        _log("no-running-instance")
        return
    target = {
        "instance_id": instance["InstanceId"],
        "arn": f"arn:{PARTITION}:ec2:{REGION}:{ACCOUNT_ID}:instance/{instance['InstanceId']}",
    }
    private_dns = instance["PrivateDnsName"]

    dist_config = cloudfront.get_distribution_config(Id=DISTRIBUTION_ID)[
        "DistributionConfig"
    ]
    orig_ids = {}
    for role in ROLES:
        origin = _origin_by_id(dist_config, role["origin_id"])
        orig_ids[role["role"]] = (
            origin["VpcOriginConfig"]["VpcOriginId"] if origin else None
        )

    resolved = _repoint_all(dist_config, target, deadline)
    keep_ids = {vpc_origin_id for vpc_origin_id in resolved.values() if vpc_origin_id}

    if resolved == orig_ids and not _domain_name_stale(dist_config, private_dns):
        # Fast path: nothing to write. Sweep still runs -- see
        # _sweep_leaked_origins' docstring for why that must not be
        # conditional on a repoint having happened.
        _sweep_leaked_origins(keep_ids)
        _publish_vpc_origin_ids(resolved)
        _log("unchanged", vpc_origin_ids=resolved, arn=target["arn"])
        return

    _write_distribution(resolved, private_dns)
    _publish_vpc_origin_ids(resolved)

    status = _wait_deployed(
        lambda: cloudfront.get_distribution(Id=DISTRIBUTION_ID)["Distribution"][
            "Status"
        ],
        DISTRIBUTION_DEPLOY_BUDGET_SECONDS,
        deadline,
    )
    if status != "Deployed":
        # The repoint already took effect (CloudFront serves the new
        # origin(s) before the distribution's Status flips back to
        # Deployed); the next scheduled tick sweeps once deploy catches up.
        _log("repointed-pending-deploy", vpc_origin_ids=resolved)
        return

    _sweep_leaked_origins(keep_ids)
    _log("repointed", vpc_origin_ids=resolved, new_arn=target["arn"])
