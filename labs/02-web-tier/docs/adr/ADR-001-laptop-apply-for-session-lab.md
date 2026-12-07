# ADR-001: Apply and destroy Lab 2 from the laptop; CI plans only

- **Status:** Accepted
- **Date:** 2026-12-07
- **Lab:** 2 (highly available, self-healing web tier)

## Context

Lab 1's pipeline applies `envs/dev` and `envs/prod` on every merge to `main`. Those environments cost nothing to keep running (VPC, subnets, route tables), so "merged code = what runs in AWS" is safe to enforce all the time.

Lab 2 creates billable resources: a load balancer, EC2 instances, interface endpoints and public IPv4 addresses, together about $0.11 per hour. The lab runs in **sessions**: build, test, capture evidence, destroy. If the pipeline applied on merge, every merged pull request would create those resources and leave them running until someone destroyed them, and a destroy would need its own workflow with permissions to delete everything.

## Decision

- Every pull request that touches `labs/02-web-tier/` runs the same checks as Lab 1 (format, validate, Checkov, gitleaks) plus a **`terraform plan`** with the read-only CI plan role. The plan role gets only the extra read actions this stack needs, added from the laptop in `ci-identity` before the Lab 2 pull request merges.
- **Apply and destroy run from the laptop**, with short-lived `aws login` credentials, at the start and end of each session, always from a saved plan (`plan -out=tfplan`).
- The apply role (`olaolu-gha-apply`) is **not** widened for Lab 2.

## Consequences

- Positive: billable resources exist only during sessions; nothing is created by a merge; the CI apply role keeps its narrow Lab 1 scope.
- Negative: Lab 2 applies bypass the pipeline's approval gate and audit trail in GitHub. Compensating controls: every change is still reviewed as a pull request with a CI plan; CloudTrail records every API call; each session's apply and destroy are logged in the cost log and evidence.
- Between sessions, the code on `main` describes resources that intentionally do **not** exist. The Lab 1 drift workflow does not check this stack, so this is not reported as drift.

## Alternatives considered

1. **Apply on merge, plus a manual destroy workflow.** Rejected: widens the apply role to create and delete load balancers, instances, IAM roles and endpoints, and a forgotten destroy keeps billing.
2. **An `enabled` variable on `main` (false between sessions), flipped by pull request.** Rejected for this lab: two pull requests per session, and the pipeline would still need the wider apply role.
