"""Prove the Lab 6 tag rule passes good code and fails each kind of bad code.

Runs the real Checkov command on every example root in fixtures/, loading the
checks exactly as CI does (--external-checks-dir), so a check that silently
fails to load (for example, a missing __init__.py) makes these tests fail too.

Run from the repository root or anywhere:
    python3 -m unittest discover -s labs/06-finops/policies/tests -v
Needs: checkov on PATH (CI installs the pinned version), or CHECKOV=/path/to/checkov.
"""
import json
import os
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
CHECKS_DIR = HERE.parent / "checks"
FIXTURES = HERE / "fixtures"
CHECKOV = os.environ.get("CHECKOV", "checkov")
PROVIDER, RESOURCE = "CKV_OLAOLU_1", "CKV_OLAOLU_2"

# example root -> (expected provider result, expected resource result or None,
#                  text that must appear in the failure details)
EXPECTED = {
    "good_permanent":         ("PASSED", "PASSED", None),
    "good_date":              ("PASSED", None, None),
    "good_var_expiry":        ("PASSED", None, None),
    "bad_no_default_tags":    ("FAILED", None, "no default_tags"),
    "bad_missing_costcenter": ("FAILED", None, "missing or empty tag CostCenter"),
    "bad_empty_owner":        ("FAILED", None, "missing or empty tag Owner"),
    "bad_environment":        ("FAILED", None, "Environment 'test'"),
    "bad_costcenter_value":   ("FAILED", None, "CostCenter 'marketing'"),
    "bad_expiry_format":      ("FAILED", None, "Expiry '31/12/2026'"),
    "bad_expiry_not_a_date":  ("FAILED", None, "not a real date"),
    "bad_expiry_local":       ("FAILED", None, "Expiry is 1983"),
    "bad_override":           ("PASSED", "FAILED", "resource sets required tag Owner"),
}


def run_checkov(root):
    """Return {check_id: [(result, details), ...]} for our two checks on one root."""
    out = subprocess.run(
        [CHECKOV, "-d", str(root), "--framework", "terraform",
         "--external-checks-dir", str(CHECKS_DIR), "--check", f"{PROVIDER},{RESOURCE}",
         "--skip-download", "-o", "json"],  # not --quiet: it hides passed checks
        capture_output=True, text=True, check=False,
    )
    report = json.loads(out.stdout)
    report = report[0] if isinstance(report, list) else report
    results = {}
    for key, label in (("passed_checks", "PASSED"), ("failed_checks", "FAILED")):
        for item in report.get("results", {}).get(key, []):
            results.setdefault(item["check_id"], []).append((label, item.get("details") or []))
    return results


class RequiredTagRule(unittest.TestCase):
    def test_every_example_root_is_listed(self):
        on_disk = {p.name for p in FIXTURES.iterdir() if p.is_dir()}
        self.assertEqual(on_disk, set(EXPECTED), "fixtures/ and EXPECTED must match")

    def test_examples(self):
        for name, (want_provider, want_resource, reason) in EXPECTED.items():
            with self.subTest(example=name):
                results = run_checkov(FIXTURES / name)
                provider = results.get(PROVIDER, [])
                self.assertEqual([r for r, _ in provider], [want_provider],
                                 f"{name}: provider check result (empty = check did not run)")
                if want_resource:
                    self.assertIn(want_resource, [r for r, _ in results.get(RESOURCE, [])])
                if reason:
                    details = " | ".join(d for _, ds in results.get(PROVIDER, []) + results.get(RESOURCE, []) for d in ds)
                    self.assertIn(reason, details, f"{name}: failure reason")


if __name__ == "__main__":
    unittest.main()
