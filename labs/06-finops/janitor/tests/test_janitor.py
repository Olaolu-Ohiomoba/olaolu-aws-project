"""Unit tests for the cost janitor, against moto (fake AWS in memory: no account, no cost).

Run from the repository root:
  python3 -m unittest discover -s labs/06-finops/janitor/tests -v
"""
import datetime as dt
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
os.environ.setdefault("AWS_DEFAULT_REGION", "us-east-2")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")       # fake values for moto;
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")   # never real credentials

import boto3  # noqa: E402
from moto import mock_aws  # noqa: E402

import janitor  # noqa: E402

REGION = "us-east-2"
FAKE_ACCOUNT = "1111" * 3  # a fake 12-digit account ID, built so secret scans do not flag the file
DEV = {"Environment": "dev"}


def tags(d):
    return [{"Key": k, "Value": v} for k, v in d.items()]


def now():
    return dt.datetime.now(dt.timezone.utc)


@mock_aws
class FinderTests(unittest.TestCase):
    def setUp(self):
        self.ec2 = boto3.client("ec2", region_name=REGION)
        self.logs = boto3.client("logs", region_name=REGION)
        self.tagging = boto3.client("resourcegroupstaggingapi", region_name=REGION)

    def volume(self, t):
        spec = [{"ResourceType": "volume", "Tags": tags(t)}] if t else []  # AWS rejects an empty tag list
        return self.ec2.create_volume(AvailabilityZone=REGION + "a", Size=1, VolumeType="gp3",
                                      TagSpecifications=spec)["VolumeId"]

    def instance(self):
        image = self.ec2.describe_images(Owners=["amazon"])["Images"][0]["ImageId"]
        return self.ec2.run_instances(ImageId=image, MinCount=1, MaxCount=1)["Instances"][0]["InstanceId"]

    def test_unattached_dev_volume_is_eligible(self):
        vid = self.volume(DEV)
        found = janitor.find_unattached_volumes(self.ec2)
        self.assertEqual([f.resource for f in found], [vid])
        self.assertEqual(janitor.decide(found[0]), "eligible: delete after the grace period")

    def test_attached_volume_is_not_waste(self):
        vid = self.volume(DEV)
        self.ec2.attach_volume(VolumeId=vid, InstanceId=self.instance(), Device="/dev/sdf")
        self.assertEqual(janitor.find_unattached_volumes(self.ec2), [])

    def test_prod_and_keep_are_never_eligible(self):
        self.volume({"Environment": "prod"})
        self.volume({"Environment": "dev", "janitor:keep": "yes"})
        self.volume({})
        decisions = sorted(janitor.decide(f) for f in janitor.find_unattached_volumes(self.ec2))
        self.assertEqual(decisions, ["kept (janitor:keep)",
                                     "report only (Environment=missing)",
                                     "report only (Environment=prod)"])

    def test_idle_address_found_associated_not(self):
        idle = self.ec2.allocate_address(Domain="vpc", TagSpecifications=[
            {"ResourceType": "elastic-ip", "Tags": tags(DEV)}])["AllocationId"]
        used = self.ec2.allocate_address(Domain="vpc")["AllocationId"]
        self.ec2.associate_address(AllocationId=used, InstanceId=self.instance())
        found = janitor.find_idle_addresses(self.ec2)
        self.assertEqual([f.resource for f in found], [idle])
        self.assertEqual(janitor.decide(found[0]), "eligible: release after the grace period")

    def test_log_group_without_retention(self):
        self.logs.create_log_group(logGroupName="/lab6/forever", tags=DEV)
        self.logs.create_log_group(logGroupName="/lab6/kept-14-days")
        self.logs.put_retention_policy(logGroupName="/lab6/kept-14-days", retentionInDays=14)
        found = janitor.find_log_groups_without_retention(self.logs)
        self.assertEqual([f.resource for f in found], ["/lab6/forever"])
        self.assertEqual(janitor.decide(found[0]), "eligible: set retention after the grace period")

    def test_old_snapshot_and_image_only_after_14_days(self):
        # moto pre-loads sample snapshots under its fake account, so check by ID, not by count.
        snap = self.ec2.create_snapshot(VolumeId=self.volume(DEV))["SnapshotId"]
        self.ec2.create_image(InstanceId=self.instance(), Name="olaolu-web-test")
        ids = lambda fs: {f.resource for f in fs}  # noqa: E731
        self.assertNotIn(snap, ids(janitor.find_old_snapshots(self.ec2, now())))
        self.assertEqual(janitor.find_old_images(self.ec2, now()), [])
        later = now() + dt.timedelta(days=15)
        self.assertIn(snap, ids(janitor.find_old_snapshots(self.ec2, later)))
        found = janitor.find_old_images(self.ec2, later)
        self.assertEqual(len(found), 1)
        self.assertEqual(janitor.decide(found[0]), "report only")

    def test_run_changes_nothing(self):
        """Report-only: after a full run, every resource still exists, unchanged."""
        vid = self.volume(DEV)
        alloc = self.ec2.allocate_address(Domain="vpc")["AllocationId"]
        self.logs.create_log_group(logGroupName="/lab6/forever", tags=DEV)
        findings, _ = janitor.run(self.ec2, self.logs, self.tagging, now())
        self.assertGreaterEqual(len(findings), 3)
        vol = self.ec2.describe_volumes(VolumeIds=[vid])["Volumes"][0]
        self.assertEqual(tag_keys(vol), {"Environment"})  # no janitor tag written
        self.assertEqual(len(self.ec2.describe_addresses(AllocationIds=[alloc])["Addresses"]), 1)
        group = self.logs.describe_log_groups(logGroupNamePrefix="/lab6/forever")["logGroups"][0]
        self.assertNotIn("retentionInDays", group)


def tag_keys(resource):
    return {t["Key"] for t in resource.get("Tags", [])}


class PureTests(unittest.TestCase):
    def test_stopped_since(self):
        self.assertEqual(janitor.stopped_since("User initiated (2026-12-01 10:00:00 GMT)"),
                         dt.datetime(2026, 12, 1, 10, tzinfo=dt.timezone.utc))
        self.assertIsNone(janitor.stopped_since(""))

    def test_expired_missing_and_ignored(self):
        full = {k: "x" for k in janitor.REQUIRED_KEYS}
        resources = [
            (f"arn:aws:ec2:us-east-2:{FAKE_ACCOUNT}:volume/vol-old", dict(full, Expiry="2026-01-01")),
            (f"arn:aws:ec2:us-east-2:{FAKE_ACCOUNT}:volume/vol-ok", dict(full, Expiry="permanent")),
            (f"arn:aws:ec2:us-east-2:{FAKE_ACCOUNT}:volume/vol-bad", dict(full, Expiry="2026-02-30")),
            (f"arn:aws:ec2:us-east-2:{FAKE_ACCOUNT}:volume/vol-notags", {}),
            (f"arn:aws:ssm:us-east-2:{FAKE_ACCOUNT}:session/someone-0abc", {}),
        ]
        found = janitor.find_expired_and_untagged(resources, dt.date(2026, 12, 14))
        got = sorted((f.kind, f.resource.rsplit("/", 1)[1]) for f in found)
        self.assertEqual(got, [("expired", "vol-bad"), ("expired", "vol-old"), ("missing-tags", "vol-notags")])

    def test_report_redacts_account_ids(self):
        f = janitor.Finding("missing-tags", f"arn:aws:ec2:us-east-2:{FAKE_ACCOUNT}:volume/vol-1", "missing Owner", "report only")
        text = janitor.report([f], {"total": 1, "full": 0}, REGION, now())
        self.assertIn("REPORT-ONLY: nothing was changed", text)
        self.assertNotIn(FAKE_ACCOUNT, text)
        self.assertIn("<ACCOUNT_ID>", text)

    def test_handler_refuses_cleanup_mode(self):
        os.environ["DRY_RUN"] = "false"
        try:
            with self.assertRaises(RuntimeError):
                janitor.handler({}, None)
        finally:
            os.environ.pop("DRY_RUN")


if __name__ == "__main__":
    unittest.main()
