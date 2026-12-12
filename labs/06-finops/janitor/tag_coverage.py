"""Tag coverage report for the Lab 6 tag standard (read-only).

Lists every resource the Resource Groups Tagging API knows in one Region and
counts how many carry all required tags. Used before and after the Phase 2
retrofit; the cost janitor (Phase 5) reuses coverage().

Read-only: calls only tag:GetResources (no charge). Account IDs in ARNs are
replaced with <ACCOUNT_ID> in the output.

Known limit: the Tagging API lists only resources that have, or once had, a
tag, so a never-tagged resource is invisible here; the janitor adds
service-specific checks for that.

Usage: python3 tag_coverage.py [--region us-east-2]
"""
import argparse
import re
from collections import Counter, defaultdict

# Same list as labs/06-finops/policies/checks/required_tags.py (the CI rule).
REQUIRED_KEYS = (
    "Project", "Environment", "Owner", "ManagedBy",
    "Lab", "Repository", "CostCenter", "Expiry",
)
ACCOUNT_RE = re.compile(r"\b\d{12}\b")


def redact(text):
    return ACCOUNT_RE.sub("<ACCOUNT_ID>", text)


def resource_type(arn):
    """arn:aws:ec2:us-east-2:123:vpc/vpc-1 -> ec2:vpc; arn:aws:s3:::bucket -> s3"""
    parts = arn.split(":", 5)
    service, rest = parts[2], parts[5]
    kind = re.split(r"[/:]", rest, maxsplit=1)[0] if ("/" in rest or ":" in rest) else ""
    return f"{service}:{kind}" if kind and service != "s3" else service


def coverage(resources):
    """resources: iterable of (arn, {tag: value}). Returns a summary dict."""
    total, full = 0, 0
    missing_by_key = Counter()
    by_type = defaultdict(lambda: [0, 0])  # type -> [resources, fully tagged]
    gaps = []
    for arn, tags in resources:
        total += 1
        missing = [k for k in REQUIRED_KEYS if not str(tags.get(k, "")).strip()]
        rtype = resource_type(arn)
        by_type[rtype][0] += 1
        if missing:
            missing_by_key.update(missing)
            gaps.append((arn, tags.get("ManagedBy", "-"), missing))
        else:
            full += 1
            by_type[rtype][1] += 1
    return {"total": total, "full": full, "missing_by_key": missing_by_key,
            "by_type": dict(by_type), "gaps": gaps}


def fetch(region):
    import boto3  # imported here so coverage() can be tested without boto3
    pages = boto3.client("resourcegroupstaggingapi", region_name=region).get_paginator("get_resources").paginate()
    for page in pages:
        for item in page["ResourceTagMappingList"]:
            yield item["ResourceARN"], {t["Key"]: t["Value"] for t in item.get("Tags", [])}


def report(summary, region):
    total, full = summary["total"], summary["full"]
    pct = 100.0 * full / total if total else 0.0
    lines = [f"Tag coverage, Region {region}: {full} of {total} resources carry all {len(REQUIRED_KEYS)} required tags ({pct:.0f}%)",
             f"Required: {', '.join(REQUIRED_KEYS)}", "",
             "Resources missing each key:"]
    lines += [f"  {k:<12} {summary['missing_by_key'].get(k, 0)}" for k in REQUIRED_KEYS]
    lines += ["", f"  {'Resource type':<38} {'count':>5} {'fully tagged':>13}"]
    lines += [f"  {t:<38} {n:>5} {f:>13}" for t, (n, f) in sorted(summary["by_type"].items())]
    lines += ["", "Resources with gaps (ARN | ManagedBy | missing keys):"]
    lines += [f"  {redact(a)} | {m} | {', '.join(miss)}" for a, m, miss in sorted(summary["gaps"])]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--region", default="us-east-2")
    args = parser.parse_args()
    print(report(coverage(fetch(args.region)), args.region))


if __name__ == "__main__":
    main()
