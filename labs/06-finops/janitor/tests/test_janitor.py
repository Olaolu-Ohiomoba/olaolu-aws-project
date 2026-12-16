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


@mock_aws
class CleanupTests(unittest.TestCase):
    """Phase 6: grace period, actions, survivors and stale flags (ADR-003, P6-1..P6-4)."""

    def setUp(self):
        self.ec2 = boto3.client("ec2", region_name=REGION)
        self.logs = boto3.client("logs", region_name=REGION)
        self.tagging = boto3.client("resourcegroupstaggingapi", region_name=REGION)
        self.t0 = dt.datetime(2026, 12, 14, 22, 0, tzinfo=dt.timezone.utc)

    def volume(self, t):
        spec = [{"ResourceType": "volume", "Tags": tags(t)}] if t else []
        return self.ec2.create_volume(AvailabilityZone=REGION + "a", Size=1, VolumeType="gp3",
                                      TagSpecifications=spec)["VolumeId"]

    def plant(self):
        """The Phase 6 drill: 3 dev waste items that must go, 3 volumes that must stay."""
        p = {"dev_vol": self.volume(DEV),
             "prod_vol": self.volume({"Environment": "prod"}),
             "keep_vol": self.volume({"Environment": "dev", "janitor:keep": "drill"}),
             "untagged_vol": self.volume({}),
             "dev_eip": self.ec2.allocate_address(Domain="vpc", TagSpecifications=[
                 {"ResourceType": "elastic-ip", "Tags": tags(DEV)}])["AllocationId"]}
        self.logs.create_log_group(logGroupName="/lab6/drill", tags=DEV)
        return p

    def run_at(self, when, dry_run=False):
        findings, _ = janitor.run(self.ec2, self.logs, self.tagging, when)
        return janitor.act(findings, self.ec2, self.logs, when, dry_run)

    def vol_tags(self, vid):
        return tag_dict_of(self.ec2.describe_volumes(VolumeIds=[vid])["Volumes"][0])

    def vol_exists(self, vid):
        return any(v["VolumeId"] == vid for v in self.ec2.describe_volumes()["Volumes"])

    def test_run_1_flags_only_dev_waste(self):
        p = self.plant()
        out = self.run_at(self.t0)
        self.assertTrue(out[p["dev_vol"]].startswith("flagged"))
        self.assertTrue(out[p["dev_eip"]].startswith("flagged"))
        self.assertTrue(out["/lab6/drill"].startswith("flagged"))
        self.assertEqual(self.vol_tags(p["dev_vol"])[janitor.FLAG_TAG], "2026-12-14T22:00:00Z")
        for survivor in ("prod_vol", "keep_vol", "untagged_vol"):
            self.assertNotIn(janitor.FLAG_TAG, self.vol_tags(p[survivor]), survivor)
            self.assertNotIn(p[survivor], out, survivor)
        self.assertTrue(self.vol_exists(p["dev_vol"]))  # flagged, not deleted

    def test_run_2_too_early_waits(self):
        p = self.plant()
        self.run_at(self.t0)
        out = self.run_at(self.t0 + dt.timedelta(hours=19, minutes=59))
        self.assertTrue(out[p["dev_vol"]].startswith("waiting"))
        self.assertTrue(self.vol_exists(p["dev_vol"]))
        self.assertEqual(len(self.ec2.describe_addresses(AllocationIds=[p["dev_eip"]])["Addresses"]), 1)

    def test_run_2_after_grace_cleans_exactly_three(self):
        p = self.plant()
        self.run_at(self.t0)
        out = self.run_at(self.t0 + dt.timedelta(hours=20))
        self.assertEqual(out[p["dev_vol"]], "done: volume deleted")
        self.assertEqual(out[p["dev_eip"]], "done: address released")
        self.assertEqual(out["/lab6/drill"], "done: retention set to 14 days")
        self.assertFalse(self.vol_exists(p["dev_vol"]))
        self.assertEqual(self.ec2.describe_addresses()["Addresses"], [])
        group = self.logs.describe_log_groups(logGroupNamePrefix="/lab6/drill")["logGroups"][0]
        self.assertEqual(group["retentionInDays"], 14)  # set, never deleted
        for survivor in ("prod_vol", "keep_vol", "untagged_vol"):
            self.assertTrue(self.vol_exists(p[survivor]), survivor)

    def test_dry_run_changes_nothing_even_after_grace(self):
        p = self.plant()
        self.run_at(self.t0)  # clean-up mode flags
        out = self.run_at(self.t0 + dt.timedelta(days=2), dry_run=True)
        self.assertTrue(out[p["dev_vol"]].startswith("would delete"))
        self.assertTrue(self.vol_exists(p["dev_vol"]))
        self.assertEqual(len(self.ec2.describe_addresses()["Addresses"]), 1)

    def test_dry_run_writes_no_flag(self):
        p = self.plant()
        out = self.run_at(self.t0, dry_run=True)
        self.assertTrue(out[p["dev_vol"]].startswith("would flag"))
        self.assertNotIn(janitor.FLAG_TAG, self.vol_tags(p["dev_vol"]))

    def test_stale_flag_removed_and_grace_restarts(self):
        """P6-3: a flagged volume that is attached, then detached later, gets a NEW grace period."""
        vid = self.volume(DEV)
        self.run_at(self.t0)
        image = self.ec2.describe_images(Owners=["amazon"])["Images"][0]["ImageId"]
        inst = self.ec2.run_instances(ImageId=image, MinCount=1, MaxCount=1)["Instances"][0]["InstanceId"]
        self.ec2.attach_volume(VolumeId=vid, InstanceId=inst, Device="/dev/sdf")
        out = self.run_at(self.t0 + dt.timedelta(hours=1))
        self.assertTrue(out[vid].startswith("removed stale"))
        self.assertNotIn(janitor.FLAG_TAG, self.vol_tags(vid))
        self.ec2.detach_volume(VolumeId=vid, InstanceId=inst)  # moto needs the instance ID
        later = self.t0 + dt.timedelta(days=30)
        out = self.run_at(later)
        self.assertTrue(out[vid].startswith("flagged"))  # not deleted on an old flag
        self.assertTrue(self.vol_exists(vid))

    def test_keep_added_after_flag_removes_flag(self):
        vid = self.volume(DEV)
        self.run_at(self.t0)
        self.ec2.create_tags(Resources=[vid], Tags=[{"Key": "janitor:keep", "Value": "changed my mind"}])
        out = self.run_at(self.t0 + dt.timedelta(days=2))
        self.assertTrue(out[vid].startswith("removed stale"))
        self.assertTrue(self.vol_exists(vid))

    def test_corrupt_flag_restarts_grace(self):
        vid = self.volume(dict(DEV, **{janitor.FLAG_TAG: "long ago"}))
        out = self.run_at(self.t0)
        self.assertTrue(out[vid].startswith("flagged"))
        self.assertTrue(self.vol_exists(vid))

    def test_report_shows_mode_and_outcomes(self):
        p = self.plant()
        findings, cov = janitor.run(self.ec2, self.logs, self.tagging, self.t0)
        out = janitor.act(findings, self.ec2, self.logs, self.t0, dry_run=False)
        text = janitor.report(findings, cov, REGION, self.t0, out, dry_run=False)
        self.assertIn("CLEAN-UP ON", text)
        self.assertIn(f"{p['dev_vol']}: 1 GiB gp3, not attached to any instance. Clean-up: flagged", text)
        self.assertIn("Clean-up: report only (Environment=prod)", text)
        self.assertNotIn("Phase 6 would", text)


def tag_dict_of(resource):
    return {t["Key"]: t["Value"] for t in resource.get("Tags", [])}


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

    def test_dry_run_must_be_true_or_false(self):
        for value, expected in (("true", True), ("TRUE", True), ("false", False)):
            os.environ["DRY_RUN"] = value
            self.assertEqual(janitor.dry_run_mode(), expected)
        for bad in ("maybe", "0", "no", ""):
            os.environ["DRY_RUN"] = bad
            with self.assertRaises(RuntimeError):
                janitor.handler({}, None)
        os.environ.pop("DRY_RUN")
        self.assertTrue(janitor.dry_run_mode())  # unset = report-only

    def test_flag_parsing(self):
        self.assertEqual(janitor.parse_flag("2026-12-14T22:00:00Z"),
                         dt.datetime(2026, 12, 14, 22, tzinfo=dt.timezone.utc))
        for bad in (None, "", "yesterday", "2026-02-30T00:00:00Z"):
            self.assertIsNone(janitor.parse_flag(bad))


if __name__ == "__main__":
    unittest.main()
