# ADR-003: Cost janitor safety model: report-only by default, dev only, grace period, IAM limits

- **Status:** Accepted
- **Date:** 2026-12-12
- **Lab:** 6 (FinOps: cost guardrails and a cost janitor)

## Context

The janitor is a scheduled Lambda function that finds waste: unattached EBS volumes, unassociated Elastic IPs, log groups without a retention policy, instances stopped for more than 7 days, resources past their `Expiry` date, and resources missing required tags. Reporting waste is safe. Removing it automatically saves money but is the riskiest thing in the lab: one bug, or one wrong tag, could delete something that matters.

The account holds shared foundations (state bucket, CloudTrail, CI roles) and two Lab 1 networks (`dev` and `prod`). None of them may ever be touched by the janitor.

## Decision

Clean-up happens only when **every one** of these layers allows it:

1. **Mode.** The function runs in report-only mode (`DRY_RUN=true`) by default. Turning clean-up on is a code change, reviewed as a pull request and applied from the laptop.
2. **Scope.** Only resources tagged `Environment=dev`, in us-east-2.
3. **Grace period.** On the first run that finds a waste item, the janitor tags it `janitor:flagged=<UTC date>` and reports it. Only a later run, at least 20 hours later, that still finds it as waste may act. The tag also shows anyone looking at the resource why it is flagged.
4. **Opt-out.** A resource tagged `janitor:keep` is reported but never changed.
5. **IAM.** The function's role can read broadly, but its change actions are limited by conditions: delete and release actions only on resources tagged `Environment=dev`; tagging only with the `janitor:flagged` key, so it cannot add or change `Environment` and widen its own reach. Each condition is proven with the IAM policy simulator in Phase 5 before clean-up is enabled.

Actions are deliberately narrow:

| Finding | Clean-up action |
| --- | --- |
| Unattached EBS volume | Delete |
| Unassociated Elastic IP | Release |
| Log group without retention | Set a 14-day retention policy (never delete) |
| Instance stopped for more than 7 days, expired `Expiry`, missing tags | Report only |

Every run writes its findings and actions to CloudWatch Logs and sends a summary by SNS email; CloudTrail records every change it makes.

## Consequences

- Positive: a bug in the code still cannot change shared, prod or untagged resources, because IAM forbids it; a person always has one full day to react; every action is visible in the report and in CloudTrail.
- Negative: clean-up takes at least a day; the janitor needs permission to add one tag. In production, a volume would be snapshotted before deletion; this lab skips that for planted dev volumes and documents it.
- The janitor's own resources are tagged `Expiry=permanent` for the lab's duration and its log group has retention, so it does not report itself.

## Alternatives considered

1. **Report only, never clean up.** Rejected: shows detection but not safe automation, which is the lab's point.
2. **Delete on first detection.** Rejected: no time for a person to react to a mistake.
3. **AWS Config rules with automatic remediation.** Deferred: more moving parts and per-evaluation cost; automatic remediation of security findings belongs to Lab 5.
4. **A third-party "nuke" tool.** Rejected: designed to delete everything in an account; far too broad for a shared account.

## Note (2026-12-14, Phase 5)

Phase 5 builds the janitor **report-only**, and its role is narrower than layer 5 above: it can only read (plus write its own logs and publish its own report). Adding the `janitor:flagged` tag needs a write permission, so it moves to Phase 6 together with the grace period and the clean-up permissions, each proven with the IAM policy simulator first. The condition keys these layers need were confirmed in AWS's service authorization reference in Phase 5: `aws:ResourceTag/${TagKey}` on `ec2:DeleteVolume`, `ec2:ReleaseAddress` and `logs:PutRetentionPolicy`, and `aws:TagKeys` on `ec2:CreateTags` and `logs:TagResource` ([p5-01](../../evidence/p5-01-janitor-docs-check.txt)).

## Note (2026-12-14, Phase 6)

Two refinements while building the clean-up:

1. **"Waste in 2 runs in a row" is implemented as "flagged at least 20 hours ago".** The first run adds `janitor:flagged=<UTC time>`; a later run acts only when that time is 20 hours old. Counting runs could be met early by a retry or an on-demand run a few minutes later; a time cannot. With one scheduled run a day, the effect is the same: at least one full day for a person to react.
2. **Stale flags are removed.** A flag on anything that is no longer eligible waste (attached again, retention set, `janitor:keep` added, retagged) is deleted, so an old flag can never shorten a new grace period. The role may therefore remove the `janitor:flagged` key on any resource, but no other key.

The IAM layer was proven with the policy simulator before and after the apply (30 of 30 each), including a `Null` condition without which "delete all tags" on a prod volume would have been allowed ([p6-01](../../evidence/p6-01-cleanup-policy-simulator.txt)).
