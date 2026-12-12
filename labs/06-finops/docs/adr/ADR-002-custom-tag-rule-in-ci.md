# ADR-002: Enforce the tag standard with our own policy-as-code rule in CI

- **Status:** Accepted (tool detail confirmed in Phase 2)
- **Date:** 2026-12-12
- **Lab:** 6 (FinOps: cost guardrails and a cost janitor)

## Context

Every Terraform root in this repository sets tags through the AWS provider's `default_tags` block: `Project`, `Environment`, `Owner`, `ManagedBy` and `Lab`. Lab 6 adds two keys: `CostCenter` (`portfolio-labs`) and `Expiry` (a date `YYYY-MM-DD` for temporary resources, `permanent` for foundations).

Nothing checks today that a root actually sets these tags. Checkov's built-in rules do not cover our standard, and its custom-policy documentation shows rules reading a resource's own `tags` block, not the provider's `default_tags`. A rule that only looked at resource blocks would wrongly fail every resource, or wrongly pass if it ignored tags altogether.

Account-level enforcement is not available here: AWS Organizations tag policies need an organization we control, and cost allocation tags are "only available in enterprise AWS" on this account type (README section 4).

## Decision

- Write **our own rule** that runs in CI **without AWS credentials** and fails a pull request when a Terraform root's AWS provider is missing any required tag key, or when `Expiry` is neither a valid date nor `permanent`.
- First candidate: a **Checkov custom check in Python** that inspects the `provider "aws"` block. If Phase 2's test shows Checkov cannot read `default_tags` reliably, the fallback is a small Python checker that parses the Terraform files and is tested the same way.
- The rule becomes a **required check** in the `protect-main` ruleset and runs on **every** pull request (a required check skipped by a path filter would block other pull requests; Lab 2 Phase 7).
- A deliberate failure test proves it blocks a merge, as for `lab2-checks`.

## Consequences

- Positive: tags are checked before anything exists; no AWS credentials or plan-role changes; writing the rule shows policy-as-code skills, not only configuration of built-in rules.
- Negative: a static rule sees only Terraform code. Resources created in the console, by tools such as Packer, or by AWS itself are not covered; the janitor's daily tag-coverage report (ADR-003) covers them after the fact.
- A resource can still override a tag with its own `tags` block. Phase 2 decides whether the rule also checks overrides.

## Alternatives considered

1. **OPA or conftest on `terraform plan` JSON.** Rejected for now: needs a plan, so AWS credentials and plan-role reads in CI (ADR-001).
2. **AWS Config `required-tags` rule.** Rejected as the main control: it reports after resources exist and bills per evaluation; the janitor already reports untagged resources daily.
3. **AWS Organizations tag policies.** Not available on this account type.
