"""Lab 6 tag standard as Checkov custom checks (ADR-002).

CKV_OLAOLU_1: every provider "aws" block sets all required tags in default_tags,
              with valid values.
CKV_OLAOLU_2: no AWS resource sets a required tag key in its own tags block
              (an override would silently replace the standard value).

Loaded in CI with: checkov --external-checks-dir labs/06-finops/policies/checks
The folder needs __init__.py, otherwise Checkov loads nothing (finding in 2B).
Tests: labs/06-finops/policies/tests (they prove each check passes and fails).
"""
import re
from datetime import date

from checkov.common.models.enums import CheckCategories, CheckResult
from checkov.terraform.checks.provider.base_check import BaseProviderCheck
from checkov.terraform.checks.resource.base_resource_check import BaseResourceCheck

REQUIRED_KEYS = (
    "Project", "Environment", "Owner", "ManagedBy",
    "Lab", "Repository", "CostCenter", "Expiry",
)
ALLOWED_ENVIRONMENTS = ("shared", "dev", "prod")
COST_CENTER = "portfolio-labs"

# Checkov evaluates a date taken from a variable default or a local as arithmetic
# (2026-12-31 becomes 1983), so Expiry must be a literal date, "permanent", or a
# direct reference to a variable without a default (Terraform validates it at apply).
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
VAR_RE = re.compile(r"^var\.[A-Za-z_][A-Za-z0-9_-]*$")


def _first(value):
    """Checkov wraps HCL values in one-element lists; unwrap them."""
    while isinstance(value, list) and len(value) == 1:
        value = value[0]
    return value


def expiry_problem(value):
    """Return None if the Expiry value is acceptable, else the reason."""
    if not isinstance(value, str):
        return f"Expiry is {value!r}: use a literal YYYY-MM-DD date, 'permanent' or var.<name>"
    if value == "permanent" or VAR_RE.match(value):
        return None
    if DATE_RE.match(value):
        try:
            date.fromisoformat(value)
            return None
        except ValueError:
            return f"Expiry {value!r} is not a real date"
    return f"Expiry {value!r}: use a literal YYYY-MM-DD date, 'permanent' or var.<name>"


def default_tags_problems(conf):
    """List every problem with a provider block's default_tags (empty list = pass)."""
    default_tags = _first(conf.get("default_tags"))
    if not isinstance(default_tags, dict):
        return ["provider has no default_tags block"]
    tags = _first(default_tags.get("tags"))
    if not isinstance(tags, dict):
        return ["default_tags.tags must be a literal map, not an expression"]

    problems = []
    for key in REQUIRED_KEYS:
        value = _first(tags.get(key))
        if value is None or (isinstance(value, str) and not value.strip()):
            problems.append(f"missing or empty tag {key}")
    env = _first(tags.get("Environment"))
    if env is not None and env not in ALLOWED_ENVIRONMENTS:
        problems.append(f"Environment {env!r} not in {ALLOWED_ENVIRONMENTS}")
    cost_center = _first(tags.get("CostCenter"))
    if cost_center is not None and cost_center != COST_CENTER:
        problems.append(f"CostCenter {cost_center!r} must be {COST_CENTER!r}")
    if "Expiry" in tags:
        reason = expiry_problem(_first(tags.get("Expiry")))
        if reason:
            problems.append(reason)
    return problems


class ProviderRequiredTags(BaseProviderCheck):
    def __init__(self):
        super().__init__(
            name="Lab 6 tag standard: provider default_tags carry all 8 required tags with valid values",
            id="CKV_OLAOLU_1",
            categories=[CheckCategories.CONVENTION],
            supported_provider=["aws"],
        )

    def scan_provider_conf(self, conf):
        problems = default_tags_problems(conf)
        self.details = problems  # shown in Checkov's output for a failed check
        return CheckResult.FAILED if problems else CheckResult.PASSED


class ResourceNoRequiredTagOverride(BaseResourceCheck):
    def __init__(self):
        super().__init__(
            name="Lab 6 tag standard: resources do not override required tags",
            id="CKV_OLAOLU_2",
            categories=[CheckCategories.CONVENTION],
            supported_resources=["aws_*"],
        )

    def scan_resource_conf(self, conf):
        tags = _first(conf.get("tags"))
        if not isinstance(tags, dict):
            # No tags, or an expression Checkov cannot resolve: nothing to compare.
            return CheckResult.PASSED
        overridden = sorted(k for k in tags if k in REQUIRED_KEYS)
        self.details = [f"resource sets required tag {k}; set it in provider default_tags only" for k in overridden]
        return CheckResult.FAILED if overridden else CheckResult.PASSED


provider_check = ProviderRequiredTags()
resource_check = ResourceNoRequiredTagOverride()
