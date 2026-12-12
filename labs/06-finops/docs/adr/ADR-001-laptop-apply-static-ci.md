# ADR-001: Apply Lab 6 from the laptop; CI runs static checks only

- **Status:** Accepted
- **Date:** 2026-12-12
- **Lab:** 6 (FinOps: cost guardrails and a cost janitor)

## Context

Lab 6 deploys a small, long-lived stack: a Lambda function (the cost janitor), its IAM role, an EventBridge Scheduler schedule, an SNS topic and a log group. Unlike Lab 2's web tier, it costs almost nothing to keep running (under $0.01 per month at list prices), so it stays deployed for the whole lab rather than only during sessions.

The stack contains an **IAM role**. Lab 1's pipeline applies only `envs/dev` and `envs/prod`, and its apply role cannot create IAM roles on purpose: a pipeline that can create roles can create one more powerful than itself.

Lab 2 also showed the cost of planning a lab in CI: the plan role needed extra read permissions for that stack (added from the laptop, then removed in Lab 2 Phase 7), and the CI plan broke when the resources it looked up were deleted. A Lab 6 plan would need reads for Lambda, IAM, Scheduler, SNS and CloudWatch Logs.

## Decision

- **Apply and destroy run from the laptop**, with short-lived `aws login` credentials, always from a saved plan (`plan -out=tfplan`) shown before any apply.
- Pull requests that touch Lab 6 run **static checks only**, with no AWS credentials: `terraform fmt` and `validate`, Checkov, the custom tag rule (ADR-002), the janitor's unit tests against mocked AWS, and, if chosen in Phase 3, a cost estimate.
- Neither the CI plan role nor the CI apply role is widened for Lab 6.

## Consequences

- Positive: CI cannot create or change IAM roles; the CI roles keep their Lab 1 scope; no CI check depends on Lab 6 resources existing.
- Negative: pull requests show no Terraform plan for Lab 6. Compensating controls: the plan is shown from the laptop and reviewed before every apply; CloudTrail records every API call; every apply is recorded in the README and evidence.
- The Lab 1 drift workflow does not check this stack. Drift in the janitor's own resources would be found only by a laptop plan (`No changes` expected), which is run at the start of each working session.

## Alternatives considered

1. **CI plans Lab 6 on pull requests (as Lab 2 did).** Rejected: widens the plan role to five more services for little gain, and repeats the Lab 2 failure mode.
2. **CI applies Lab 6 on merge.** Rejected: the apply role would need `iam:CreateRole`, `iam:PutRolePolicy` and `iam:PassRole`, which is a privilege-escalation path from the pipeline.
