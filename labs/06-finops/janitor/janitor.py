"""Cost janitor for Lab 6: finds waste and untagged resources and reports them.

Phase 5: REPORT-ONLY. The function refuses to run unless DRY_RUN is "true";
clean-up (and the janitor:flagged grace-period tag) arrives in Phase 6 with its
own IAM permissions, proven with the IAM policy simulator first (ADR-003).

What it reports (Lab 6 decision P5-1):
  unattached EBS volumes, unassociated Elastic IPs, log groups without a
  retention policy, instances stopped for more than 7 days, snapshots and AMIs
  older than 14 days, resources past their Expiry date, and resources missing
  required tags. AWS-made Session Manager records (ssm:session) are ignored.

For each finding it also states what Phase 6 would be allowed to do with it
(decide()): only Environment=dev, never with janitor:keep, and only the actions
in ADR-003 (delete volume, release address, set log retention); everything else
is report-only.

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
LOG_RETENTION_DAYS = 14          # what Phase 6 would set
IGNORED_TYPES = {"ssm:session"}  # AWS-made records, not resources anyone created
KEEP_TAG = "janitor:keep"


@dataclass(frozen=True)
class Finding:
    kind: str          # e.g. "unattached-volume"
    resource: str      # resource ID or ARN
    detail: str        # human-readable reason
    planned: str       # what Phase 6 could do: "delete", "release", "set retention" or "report only"
    tags: dict = field(default_factory=dict, compare=False)


def tag_dict(tag_list):
    """[{'Key': 'a', 'Value': 'b'}] -> {'a': 'b'} (EC2 style)."""
    return {t["Key"]: t["Value"] for t in tag_list or []}


def decide(finding):
    """What the janitor may do with a finding once clean-up exists (ADR-003)."""
    if KEEP_TAG in finding.tags:
        return "kept (janitor:keep)"
    if finding.planned == "report only":
        return "report only"
    env = finding.tags.get("Environment")
    if env not in ("dev", "prod"):  # FAILURE TEST (Phase 5D): deliberate bug, reverted next commit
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
                               "set retention", tags))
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


def report(findings, cov, region, now):
    total, full = cov["total"], cov["full"]
    lines = [f"Cost janitor report, {region}, {now.strftime('%Y-%m-%d %H:%M UTC')} (REPORT-ONLY: nothing was changed)",
             f"Findings: {len(findings)}. Tag coverage: {full} of {total} resources carry all {len(REQUIRED_KEYS)} required tags.",
             ""]
    if not findings:
        lines.append("No waste found.")
    for f in sorted(findings, key=lambda f: (f.kind, f.resource)):
        lines.append(f"- [{f.kind}] {f.resource}: {f.detail}. Phase 6 would: {decide(f)}")
    return redact("\n".join(lines))


def handler(event, context):
    if os.environ.get("DRY_RUN", "true").lower() != "true":
        raise RuntimeError("Phase 5 janitor is report-only: DRY_RUN must be 'true' (clean-up arrives in Phase 6)")
    import boto3
    region = os.environ.get("AWS_REGION", "us-east-2")
    now = dt.datetime.now(dt.timezone.utc)
    findings, cov = run(boto3.client("ec2", region_name=region), boto3.client("logs", region_name=region),
                        boto3.client("resourcegroupstaggingapi", region_name=region), now)
    text = report(findings, cov, region, now)
    for f in findings:  # one structured log line per finding (CloudWatch Logs)
        print(json.dumps({"kind": f.kind, "resource": redact(f.resource), "decision": decide(f)}))
    topic = os.environ.get("TOPIC_ARN")
    if topic:
        boto3.client("sns", region_name=region).publish(
            TopicArn=topic, Subject=f"Cost janitor: {len(findings)} finding(s) in {region}", Message=text)
    return {"findings": len(findings), "coverage": f"{cov['full']}/{cov['total']}"}


if __name__ == "__main__":
    import boto3
    region = os.environ.get("AWS_REGION", "us-east-2")
    now = dt.datetime.now(dt.timezone.utc)
    f, c = run(boto3.client("ec2", region_name=region), boto3.client("logs", region_name=region),
               boto3.client("resourcegroupstaggingapi", region_name=region), now)
    print(report(f, c, region, now))
