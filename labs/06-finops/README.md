# Lab 6: FinOps: Cost Guardrails and a Cost Janitor

> **Status: in progress (started 2026-12-12).** Phase 1 (design and prerequisites) complete; Phase 2 (tag standard and CI tag rule) next. Sections marked *planned* describe the design, not results; they are filled in from what is actually built and tested.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** cloud spend that nobody notices and nobody owns until the bill arrives: forgotten resources keep billing, untagged resources cannot be traced to an owner, and budget alerts arrive late and do nothing.
- **What this lab builds (planned):** a tag standard (`CostCenter`, `Expiry`) enforced by a policy-as-code rule in CI, applied to Lab 1 as well; a cost estimate on every pull request; earlier budget alerts; and a **cost janitor**, a scheduled Python (boto3) Lambda function that finds waste and untagged resources, emails a report and, for dev resources only, cleans up after a grace period.
- **Results (lab measurements):** *to be filled in from tested results.*

## 2. Why this lab: the problem and the evidence

**Job-market evidence.** In my analysis of 2,385 US cloud job postings (HiringCafe, November 2026), **AWS** appeared in 52% of postings, **infrastructure as code** in 42%, **Python** in 40%, **Terraform** in 38% and **CI/CD** in 11%. See the [portfolio README](../../README.md#how-these-labs-were-chosen) for the method.

**The production problem these skills solve.** Test resources outlive the work they were created for: an unattached disk, an Elastic IP nobody released, a log group that keeps data forever. Each costs little, but together they grow every month. Resources without owner or cost-centre tags cannot be charged back to a team, so nobody feels responsible for them. Budget alerts fire only after the money is spent, and cleaning up by hand depends on one careful person remembering every service. (Lab 2 relied on exactly that: a manual 15-category leftover check after every session.)

Requirements:
1. Every resource created by code carries an owner, a cost centre and an expiry; a change without them fails CI.
2. The cost of a change is visible on the pull request, before it is merged.
3. Budget warnings arrive early (actual and forecast), not only at 100%.
4. Waste and untagged resources are found automatically, every day, and reported.
5. Automatic clean-up is safe by default: report-only unless enabled, dev resources only, after a grace period, with an opt-out tag, and limited by IAM as well as by code.

## 3. Architecture

*Planned design; updated as built.*

```mermaid
flowchart TB
    subgraph gh["GitHub (pull request checks, no AWS credentials)"]
        rule[Tag rule<br/>custom Checkov check]
        tests[Janitor unit tests<br/>mocked AWS]
        cost[Cost estimate<br/>Infracost, optional]
    end

    laptop([Laptop: terraform apply]) --> lambda

    subgraph aws["AWS account, us-east-2"]
        sched[EventBridge Scheduler<br/>once a day] --> lambda[Cost janitor<br/>Lambda, Python 3.15, arm64]
        lambda -->|read| apis[EC2, CloudWatch Logs,<br/>Resource Groups Tagging API]
        lambda -->|"clean up: Environment=dev only,<br/>after 2 runs, not janitor:keep"| waste[(Waste:<br/>volumes, Elastic IPs,<br/>log groups without retention)]
        lambda --> sns[SNS topic] -->|daily report| mail([Email])
        lambda --> logs[Log group<br/>14-day retention]
        trail[CloudTrail<br/>from Lab 1] -.->|records every change| waste
        budget[Budget from Lab 1<br/>50%, 80% actual, 100% forecast] --> mail
    end
```

## 4. Design decisions

| # | Decision | Choice | Why |
| --- | --- | --- | --- |
| D1 | Code location | New folder `labs/06-finops/` (`terraform/` with state key `lab6/terraform.tfstate`, `janitor/`, `docs/adr/`); the budget stays in Lab 1's `envs/account` | Same layout as Lab 2; the existing budget is extended, not duplicated |
| D2 | Who applies | Apply from the laptop; CI runs static checks only (format, validate, Checkov, the tag rule, janitor unit tests, cost estimate), with no AWS plan for Lab 6 | The janitor needs its own IAM role, and letting CI create IAM roles is a privilege-escalation risk; a CI plan would also widen the plan role again. See [ADR-001](docs/adr/ADR-001-laptop-apply-static-ci.md) |
| D3 | Tag standard | Add `CostCenter` (`portfolio-labs`) and `Expiry` (a date for temporary resources, `permanent` for foundations); retrofit Lab 1 through code | Cost ownership needs every resource tagged; a tag-coverage report before and after gives a measurable result |
| D4 | Tag enforcement | Our own policy-as-code rule, run in CI without AWS credentials; tool chosen after a test of how it reads provider `default_tags` | Writing a rule, not only using built-in ones; no plan-role change. See [ADR-002](docs/adr/ADR-002-custom-tag-rule-in-ci.md) |
| D5 | Janitor safety | Report-only by default; clean-up only for `Environment=dev`, after the resource is waste in 2 runs in a row, and never with `janitor:keep`; delete permissions limited by tag conditions in IAM; log groups get a retention policy, never deleted | Four independent layers, so a bug cannot remove shared or prod resources. See [ADR-003](docs/adr/ADR-003-janitor-safety-model.md) |
| D6 | Reporting | SNS email (address kept in git-ignored `terraform.tfvars`) plus CloudWatch Logs with 14-day retention | No credentials leave AWS; without retention the janitor would report its own log group |
| D7 | Billing features | Budget alerts at 50% and 80% of actual spend and 100% of forecast on the existing $10 budget | Earlier warning at no cost |

**Account limitation (checked 2026-12-12).** On this project-based account, **cost allocation tags** and **Cost Anomaly Detection** are not available: the Cost Management menu shows only Cost Explorer, Free Tier and Budgets ([p1-01](evidence/p1-01-cost-management-menu.png)), and their direct links show "This feature is only available in enterprise AWS" ([p1-02](evidence/p1-02-cost-features-enterprise-only.png)). AWS documents both as management-account features. Both are left out; the janitor's tag-coverage report answers "who owns this?" instead.

## 5. Prerequisites

- Lab 1 complete: state bucket, CloudTrail, the budget in `envs/account`, CI roles and pipelines.
- Workstation: Terraform 1.17.2, AWS CLI 2.42.6, Python 3.12 (local tests; the function runs on Lambda's Python 3.15). *Planned:* moto (mocked AWS for unit tests), Infracost (Phase 3, if chosen).

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design and prerequisites: scope, decisions, account checks, prices, README skeleton, ADRs | Complete (2026-12-12) |
| 2 | Tag standard and CI tag rule; Lab 1 retrofit; tag coverage before and after | Planned |
| 3 | Cost estimate on pull requests (Infracost, optional) | Planned |
| 4 | Budget alerts (50%, 80%, 100% forecast) | Planned |
| 5 | Cost janitor in report-only mode, with tests and IAM proof | Planned |
| 6 | Planted-waste drill: detection, then dev-only clean-up | Planned |
| 7 | Wrap-up: README, controls, cost, cleanup | Planned |

### Phase 1: design and prerequisites

**Goal:** settle scope, decisions and costs, and find out what this account type allows, before writing any code.

| Part | What was done | Result |
| --- | --- | --- |
| 1-A | Reviewed the roadmap design against Labs 1 and 2 and this account | Kept: tag standard with a CI rule, cost estimate on pull requests, budget alerts, the janitor as the core. Reused rather than rebuilt: the budget, `default_tags`, the CI pipeline. Dropped: off-hours scheduling (lab environments already run only in sessions) and a planted NAT gateway (excluded by the project's cost rules) |
| 1-B | Seven design decisions (D1 to D7, section 4) | Agreed; the three with real trade-offs recorded as ADR-001 to ADR-003 in [`docs/adr/`](docs/adr/) |
| 1-C | Account checks in the console and AWS documentation | Cost allocation tags and Cost Anomaly Detection not available on this account type (p1-01, p1-02) |
| 1-D | List prices checked with the AWS Price List API (us-east-2, 2026-12-12) | Janitor under $0.01 per month; drill about $0.25 (section 11; [p1-03](evidence/p1-03-price-list-check.txt)) |

No AWS resources were created in this phase.

## 7. Testing and validation

*Planned:* janitor unit tests against mocked AWS in CI; a pull request with a missing tag fails CI; the janitor's first report checked against what actually exists; IAM tag conditions proven with the policy simulator.

## 8. Failure and recovery

*Planned drill:* plant an unattached volume, an unassociated Elastic IP and a log group without retention, all tagged dev; the first run reports them; the second run cleans them up; an identical resource without the dev tag, or with `janitor:keep`, must be left alone.

## 9. Security considerations

*Planned:* the janitor's role can read broadly but delete only resources tagged `Environment=dev`; report-only by default; every action recorded by CloudTrail; no credentials or tokens stored in AWS for reporting.

## 10. Controls and compliance

*Planned mapping (rows added to [the control matrix](../../docs/compliance/control-matrix.md) as each control is built and verified):* CM-8 (component inventory) and CM-3 (configuration change control), plus others where they fit, each checked against the NIST SP 800-53 Rev. 5 catalogue before it is written.

## 11. Cost by design

List prices verified with the AWS Price List API for us-east-2 on 2026-12-12 ([p1-03](evidence/p1-03-price-list-check.txt)):

| Item | Price | Lab use | Estimate |
| --- | --- | --- | --- |
| Lambda (arm64) | $0.20 per million requests; $0.0000133334 per GB-second | 1 run a day, about 10 s at 256 MB | under $0.01 per month |
| EventBridge Scheduler | 14 million invocations per month free, then $1.00 per million | 30 a month | $0 |
| SNS email | first 1,000 per month free, then $2.00 per 100,000 | about 30 a month | $0 |
| CloudWatch Logs | $0.50 per GB ingested; $0.03 per GB-month stored | a few KB a day, 14-day retention | under $0.01 per month |
| AWS Budgets alerts | free | 3 alerts on 1 budget | $0 |
| Planted gp3 volume | $0.08 per GB-month | 1 GB for about 2 days | about $0.01 |
| Planted idle Elastic IP | $0.005 per hour | about 48 hours | about $0.24 |

**Costs deliberately avoided:** a planted NAT gateway ($0.045 per hour plus $0.045 per GB); the Cost Explorer API ($0.01 per request; the console is used instead).
**Hidden costs:** an idle Elastic IP bills every hour it exists; log groups without retention keep data, and bill for it, forever.
**Actual spend:** *recorded in [the cost log](../../docs/cost-log.md).*

## 12. Cleanup

*Planned:* planted resources removed and checked after the drill; at the end of the lab, keep or destroy the janitor (decided in Phase 7), then `terraform state list` empty and a leftover check.

## 13. Results: before and after

*To be filled in.*

## 14. Lessons learned

*To be filled in.*

## 15. Next

*To be filled in.*
