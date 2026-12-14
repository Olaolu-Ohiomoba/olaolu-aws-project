"""Cost janitor for Lab 6: finds waste and untagged resources, reports them and,
when clean-up is on, removes dev waste after a grace period.

Modes (environment variable DRY_RUN; any other value is refused):
  "true"  -> REPORT-ONLY: reads, reports, changes nothing (the default).
  "false" -> CLEAN-UP (Phase 6): for eligible waste only (Environment=dev, no
             janitor:keep, a volume / Elastic IP / log group without retention):
             run 1 adds the tag janitor:flagged=<UTC time>; a later run, at least
             GRACE_HOURS after the flag, deletes the volume, releases the address
             or sets a 14-day retention. A flag on anything that is no longer
             eligible is removed, so an old flag can never shorten a new grace
             period (decision P6-3). IAM limits the same actions to dev-tagged
             resources and to the janitor:flagged key (ADR-003).

What it reports (Lab 6 decision P5-1):
  unattached EBS volumes, unassociated Elastic IPs, log groups without a
  retention policy, instances stopped for more than 7 days, snapshots and AMIs
  older than 14 days, resources past their Expiry date, and resources missing
  required tags. AWS-made Session Manager records (ssm:session) are ignored.

decide() states for each finding whether clean-up may touch it at all; act()
applies the grace period and makes the change (only when DRY_RUN is "false").

Runs in Lambda (handler) or locally (python3 janitor.py, uses your aws login
session, prints the report, sends nothing).
"""
import datetime as dt
import json
import os
import re
from dataclasses import dataclass, field

from tag_coverage import REQUIRED_KEYS, coverage, redact, resource_type

STOPPED_DAYS = 7
OLD_IMAGE_DAYS = 14
LOG_RETENTION_DAYS = 14          # what clean-up sets on a log group without retention
GRACE_HOURS = 20                 # flag age needed before acting (daily runs: about one day)
IGNORED_TYPES = {"ssm:session"}  # AWS-made records, not resources anyone created
KEEP_TAG = "janitor:keep"
FLAG_TAG = "janitor:flagged"
FLAG_FORMAT = "%Y-%m-%dT%H:%M:%SZ"


@dataclass(frozen=True)
class Finding:
    kind: str          # e.g. "unattached-volume"
    resource: str      # resource ID or ARN
    detail: str        # human-readable reason
    planned: str       # what Phase 6 could do: "delete", "release", "set retention" or "report only"
    tags: dict = field(default_factory=dict, compare=False)
    arn: str = ""      # log groups: the ARN used for tagging (EC2 uses the ID)


def tag_dict(tag_list):
    """[{'Key': 'a', 'Value': 'b'}] -> {'a': 'b'} (EC2 style)."""
    return {t["Key"]: t["Value"] for t in tag_list or []}


def decide(finding):
    """Whether clean-up may touch this finding at all (ADR-003)."""
    if KEEP_TAG in finding.tags:
        return "kept (janitor:keep)"
    if finding.planned == "report only":
        return "report only"
    env = finding.tags.get("Environment")
    if env != "dev":
        return f"report only (Environment={env or 'missing'})"
    return f"eligible: {finding.planned} after the grace period"


def age_days(when, now):
    return (now - when).total_seconds() / 86400


# ---------- finders: each reads one service and returns findings ----------

def find_unattached_volumes(ec2):
    out = []
    pages = ec2.get_paginator("describe_volumes").paginate(
        Filters=[{"Name": "status", "Values": ["available"]}])
    for page in pages:
        for v in page["Volumes"]:
            out.append(Finding("unattached-volume", v["VolumeId"],
                               f"{v['Size']} GiB {v['VolumeType']}, not attached to any instance",
                               "delete", tag_dict(v.get("Tags"))))
    return out


def find_idle_addresses(ec2):
    out = []
    for a in ec2.describe_addresses()["Addresses"]:
        if not a.get("AssociationId"):
            out.append(Finding("idle-elastic-ip", a.get("AllocationId", a.get("PublicIp", "?")),
                               "Elastic IP not associated (bills every hour)",
                               "release", tag_dict(a.get("Tags"))))
    return out


def find_log_groups_without_retention(logs):
    out = []
    for page in logs.get_paginator("describe_log_groups").paginate():
        for g in page["logGroups"]:
            if g.get("retentionInDays"):
                continue
            arn = g["arn"][:-2] if g["arn"].endswith(":*") else g["arn"]
            tags = logs.list_tags_for_resource(resourceArn=arn).get("tags", {})
            out.append(Finding("log-group-no-retention", g["logGroupName"],
                               "no retention policy: keeps (and bills for) data forever",
                               "set retention", tags, arn))
    return out


STOPPED_RE = re.compile(r"\((\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) GMT\)")


def stopped_since(reason):
    """'User initiated (2026-12-01 10:00:00 GMT)' -> aware datetime, or None if unknown."""
    m = STOPPED_RE.search(reason or "")
    if not m:
        return None
    return dt.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S").replace(tzinfo=dt.timezone.utc)


def find_long_stopped_instances(ec2, now):
    out = []
    pages = ec2.get_paginator("describe_instances").paginate(
        Filters=[{"Name": "instance-state-name", "Values": ["stopped"]}])
    for page in pages:
        for r in page["Reservations"]:
            for i in r["Instances"]:
                since = stopped_since(i.get("StateTransitionReason"))
                if since is None or age_days(since, now) > STOPPED_DAYS:
                    when = since.date().isoformat() if since else "unknown date"
                    out.append(Finding("long-stopped-instance", i["InstanceId"],
                                       f"stopped since {when}; its volumes still bill",
                                       "report only", tag_dict(i.get("Tags"))))
    return out


def find_old_snapshots(ec2, now):
    out = []
    for page in ec2.get_paginator("describe_snapshots").paginate(OwnerIds=["self"]):
        for s in page["Snapshots"]:
            if age_days(s["StartTime"], now) > OLD_IMAGE_DAYS:
                out.append(Finding("old-snapshot", s["SnapshotId"],
                                   f"{s['VolumeSize']} GiB, created {s['StartTime'].date().isoformat()}",
                                   "report only", tag_dict(s.get("Tags"))))
    return out


def find_old_images(ec2, now):
    out = []
    for img in ec2.describe_images(Owners=["self"])["Images"]:
        created = dt.datetime.fromisoformat(img["CreationDate"].replace("Z", "+00:00"))
        if age_days(created, now) > OLD_IMAGE_DAYS:
            out.append(Finding("old-image", img["ImageId"],
                               f"{img.get('Name', '?')}, created {created.date().isoformat()}; its snapshots bill",
                               "report only", tag_dict(img.get("Tags"))))
    return out


def find_expired_and_untagged(resources, today):
    """resources: iterable of (arn, tags) from the Tagging API."""
    out = []
    for arn, tags in resources:
        if resource_type(arn) in IGNORED_TYPES:
            continue
        expiry = tags.get("Expiry", "")
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", expiry):
            try:
                if dt.date.fromisoformat(expiry) < today:
                    out.append(Finding("expired", arn, f"Expiry {expiry} has passed", "report only", tags))
            except ValueError:
                out.append(Finding("expired", arn, f"Expiry {expiry} is not a real date", "report only", tags))
        missing = [k for k in REQUIRED_KEYS if not str(tags.get(k, "")).strip()]
        if missing:
            out.append(Finding("missing-tags", arn, "missing " + ", ".join(missing), "report only", tags))
    return out


# ---------- run and report ----------

def tagged_resources(tagging):
    for page in tagging.get_paginator("get_resources").paginate():
        for item in page["ResourceTagMappingList"]:
            yield item["ResourceARN"], {t["Key"]: t["Value"] for t in item.get("Tags", [])}


def run(ec2, logs, tagging, now):
    """Read-only: returns (findings, tag coverage summary)."""
    resources = list(tagged_resources(tagging))
    counted = [(a, t) for a, t in resources if resource_type(a) not in IGNORED_TYPES]
    findings = (find_unattached_volumes(ec2) + find_idle_addresses(ec2)
                + find_log_groups_without_retention(logs) + find_long_stopped_instances(ec2, now)
                + find_old_snapshots(ec2, now) + find_old_images(ec2, now)
                + find_expired_and_untagged(resources, now.date()))
    return findings, coverage(counted)


# ---------- clean-up (Phase 6) ----------

def parse_flag(value):
    """'2026-12-14T22:00:00Z' -> aware datetime; anything else -> None (treated as no flag)."""
    try:
        return dt.datetime.strptime(value or "", FLAG_FORMAT).replace(tzinfo=dt.timezone.utc)
    except ValueError:
        return None


def flagged_resources(ec2, logs):
    """Every volume, Elastic IP and log group that carries janitor:flagged: [(kind, id, arn)]."""
    out = []
    flt = [{"Name": "tag-key", "Values": [FLAG_TAG]}]
    for page in ec2.get_paginator("describe_volumes").paginate(Filters=flt):
        out += [("unattached-volume", v["VolumeId"], "") for v in page["Volumes"]]
    out += [("idle-elastic-ip", a["AllocationId"], "") for a in ec2.describe_addresses(Filters=flt)["Addresses"]]
    for page in logs.get_paginator("describe_log_groups").paginate():
        for g in page["logGroups"]:
            arn = g["arn"][:-2] if g["arn"].endswith(":*") else g["arn"]
            if FLAG_TAG in logs.list_tags_for_resource(resourceArn=arn).get("tags", {}):
                out.append(("log-group-no-retention", g["logGroupName"], arn))
    return out


def set_flag(ec2, logs, f, value):
    if f.arn:
        logs.tag_resource(resourceArn=f.arn, tags={FLAG_TAG: value})
    else:
        ec2.create_tags(Resources=[f.resource], Tags=[{"Key": FLAG_TAG, "Value": value}])


def remove_flag(ec2, logs, kind, resource, arn):
    if arn:
        logs.untag_resource(resourceArn=arn, tagKeys=[FLAG_TAG])
    else:
        ec2.delete_tags(Resources=[resource], Tags=[{"Key": FLAG_TAG}])


def clean(ec2, logs, f):
    if f.kind == "unattached-volume":
        ec2.delete_volume(VolumeId=f.resource)
        return "done: volume deleted"
    if f.kind == "idle-elastic-ip":
        ec2.release_address(AllocationId=f.resource)
        return "done: address released"
    if f.kind == "log-group-no-retention":
        logs.put_retention_policy(logGroupName=f.resource, retentionInDays=LOG_RETENTION_DAYS)
        return f"done: retention set to {LOG_RETENTION_DAYS} days"
    raise ValueError(f"no clean-up action for {f.kind}")  # decide() never lets this happen


def act(findings, ec2, logs, now, dry_run):
    """Apply the grace period. Returns {resource: outcome}. With dry_run=True nothing is changed."""
    outcomes, eligible = {}, set()
    for f in findings:
        if not decide(f).startswith("eligible"):
            continue
        eligible.add(f.resource)
        flagged_at = parse_flag(f.tags.get(FLAG_TAG))
        try:
            if flagged_at is None:
                due = (now + dt.timedelta(hours=GRACE_HOURS)).strftime("%Y-%m-%d %H:%M UTC")
                if not dry_run:
                    set_flag(ec2, logs, f, now.strftime(FLAG_FORMAT))
                outcomes[f.resource] = f"{'would flag' if dry_run else 'flagged'}; clean-up from {due} at the earliest"
            elif now - flagged_at >= dt.timedelta(hours=GRACE_HOURS):
                outcomes[f.resource] = f"would {f.planned} (flagged {flagged_at:%Y-%m-%d %H:%M} UTC)" if dry_run \
                    else clean(ec2, logs, f)
            else:
                due = (flagged_at + dt.timedelta(hours=GRACE_HOURS)).strftime("%Y-%m-%d %H:%M UTC")
                outcomes[f.resource] = f"waiting: grace period until {due}"
        except Exception as e:  # e.g. AccessDenied: report it, carry on with the rest
            outcomes[f.resource] = f"FAILED: {type(e).__name__}: {getattr(e, 'response', {}).get('Error', {}).get('Code', e)}"
    # Stale flags: flagged, but no longer eligible waste (attached again, retention set, kept, retagged).
    for kind, resource, arn in flagged_resources(ec2, logs):
        if resource in eligible:
            continue
        try:
            if not dry_run:
                remove_flag(ec2, logs, kind, resource, arn)
            outcomes[resource] = f"{'would remove' if dry_run else 'removed'} stale {FLAG_TAG} (no longer eligible waste)"
        except Exception as e:
            outcomes[resource] = f"FAILED to remove stale flag: {type(e).__name__}"
    return outcomes


def report(findings, cov, region, now, outcomes=None, dry_run=True):
    outcomes = outcomes or {}
    total, full = cov["total"], cov["full"]
    mode = "REPORT-ONLY: nothing was changed" if dry_run else "CLEAN-UP ON: Environment=dev waste only, after the grace period"
    lines = [f"Cost janitor report, {region}, {now.strftime('%Y-%m-%d %H:%M UTC')} ({mode})",
             f"Findings: {len(findings)}. Tag coverage: {full} of {total} resources carry all {len(REQUIRED_KEYS)} required tags.",
             ""]
    if not findings:
        lines.append("No waste found.")
    for f in sorted(findings, key=lambda f: (f.kind, f.resource)):
        lines.append(f"- [{f.kind}] {f.resource}: {f.detail}. Clean-up: {outcomes.get(f.resource, decide(f))}")
    found = {f.resource for f in findings}
    for resource, outcome in sorted(outcomes.items()):
        if resource not in found:  # stale flags on resources that are not findings any more
            lines.append(f"- [stale-flag] {resource}: {outcome}")
    return redact("\n".join(lines))


def dry_run_mode():
    """DRY_RUN must be exactly 'true' or 'false' (fail closed on anything else)."""
    value = os.environ.get("DRY_RUN", "true").strip().lower()
    if value not in ("true", "false"):
        raise RuntimeError(f"DRY_RUN must be 'true' or 'false', not {value!r}")
    return value == "true"


def handler(event, context):
    dry_run = dry_run_mode()
    import boto3
    region = os.environ.get("AWS_REGION", "us-east-2")
    now = dt.datetime.now(dt.timezone.utc)
    ec2, logs = boto3.client("ec2", region_name=region), boto3.client("logs", region_name=region)
    findings, cov = run(ec2, logs, boto3.client("resourcegroupstaggingapi", region_name=region), now)
    outcomes = act(findings, ec2, logs, now, dry_run)
    text = report(findings, cov, region, now, outcomes, dry_run)
    for f in findings:  # one structured log line per finding (CloudWatch Logs)
        print(json.dumps({"kind": f.kind, "resource": redact(f.resource), "decision": decide(f),
                          "outcome": outcomes.get(f.resource, "-")}))
    for resource, outcome in outcomes.items():
        if resource not in {f.resource for f in findings}:
            print(json.dumps({"kind": "stale-flag", "resource": redact(resource), "outcome": outcome}))
    done = sum(1 for o in outcomes.values() if o.startswith("done"))
    failed = sum(1 for o in outcomes.values() if o.startswith("FAILED"))
    topic = os.environ.get("TOPIC_ARN")
    if topic:
        boto3.client("sns", region_name=region).publish(
            TopicArn=topic, Message=text,
            Subject=f"Cost janitor: {len(findings)} finding(s), {done} cleaned, {failed} failed in {region}")
    return {"findings": len(findings), "cleaned": done, "failed": failed, "dry_run": dry_run,
            "coverage": f"{cov['full']}/{cov['total']}"}


if __name__ == "__main__":  # laptop: always report-only, whatever DRY_RUN says
    import boto3
    region = os.environ.get("AWS_REGION", "us-east-2")
    now = dt.datetime.now(dt.timezone.utc)
    ec2, logs = boto3.client("ec2", region_name=region), boto3.client("logs", region_name=region)
    f, c = run(ec2, logs, boto3.client("resourcegroupstaggingapi", region_name=region), now)
    print(report(f, c, region, now, act(f, ec2, logs, now, dry_run=True), dry_run=True))
