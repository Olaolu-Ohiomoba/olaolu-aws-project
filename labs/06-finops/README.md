# Lab 6: FinOps: Cost Guardrails and a Cost Janitor

> **Status: in progress (started 2026-12-12).** Phases 1 (design) and 2 (tag standard and CI tag rule) complete; Phase 3 (cost estimate on pull requests) next. Sections marked *planned* describe the design, not results; they are filled in from what is actually built and tested.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** cloud spend that nobody notices and nobody owns until the bill arrives: forgotten resources keep billing, untagged resources cannot be traced to an owner, and budget alerts arrive late and do nothing.
- **What this lab builds (planned):** a tag standard (`CostCenter`, `Expiry`) enforced by a policy-as-code rule in CI, applied to Lab 1 as well; a cost estimate on every pull request; earlier budget alerts; and a **cost janitor**, a scheduled Python (boto3) Lambda function that finds waste and untagged resources, emails a report and, for dev resources only, cleans up after a grace period.
- **Results so far (lab measurements):** tag coverage of the resources AWS can list went from **0 of 22 to 21 of 22** (the last is an AWS-made session record); every Terraform root now carries 8 required tags, and a pull request that drops one cannot merge (Phase 2).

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
| 2 | Tag standard and CI tag rule; Lab 1 retrofit; tag coverage before and after | Complete (2026-12-12) |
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

### Phase 2: tag standard and CI tag rule

**Goal:** every resource created by code carries an owner, a cost centre and an expiry, a change without them cannot merge, and the effect is measured in AWS.

**Tag standard (8 required keys, in each root's provider `default_tags`):** `Project`, `Environment` (`shared`, `dev` or `prod`), `Owner`, `ManagedBy`, `Lab`, `Repository`, `CostCenter` (`portfolio-labs`), `Expiry` (a `YYYY-MM-DD` date or `permanent`). `Repository` was already in 3 roots but missing in the 3 shared ones: the inconsistency a rule exists to catch.

| Part | What was done | Result |
| --- | --- | --- |
| 2-A | Design: inventory of the 6 Terraform roots and their tags; decisions P2-1 to P2-6 (8 keys; Lab 2 code included; Checkov route; example roots; one branch, laptop roots applied before merge; coverage script) | Agreed |
| 2-B | Test whether a Checkov custom check can read provider `default_tags` (local, no AWS) | Yes, with real values, in all 6 roots. Two traps found: the checks folder needs `__init__.py` or Checkov silently loads nothing, and a date taken from a variable default or a `local` is evaluated as arithmetic (`2026-12-31` becomes `1983`) ([p2-01](evidence/p2-01-checkov-default-tags-spike.txt)) |
| 2-C | The rule in [`policies/checks/required_tags.py`](policies/checks/required_tags.py): **CKV_OLAOLU_1** (every `provider "aws"` sets all 8 keys with valid values; `Expiry` must be a real date, `permanent` or a `var.` reference, so the 1983 case fails) and **CKV_OLAOLU_2** (no AWS resource overrides a required key in its own `tags`). 12 example roots (3 good, 9 bad) and [a test](policies/tests/test_required_tags.py) that runs the real `checkov` command on each. Added to the existing required `checkov` job | 12/12 as expected; with `__init__.py` removed, 12/12 fail (a rule that does not load cannot pass unnoticed). On the repository: 6/6 roots failed before the retrofit, 0 resources overrode a tag |
| 2-D | [`janitor/tag_coverage.py`](janitor/tag_coverage.py): read-only report from the Resource Groups Tagging API (free), reused by the janitor in Phase 5 | Before: **0 of 22 resources** with all 8 tags ([p2-02](evidence/p2-02-tag-coverage-before.txt)) |
| 2-E | Tags added in all 6 roots. Lab 2's `Expiry` is a **required variable** with a date check and no default, so every future session states when its resources may go. Laptop-only roots applied from the branch before merging, each after a reviewed plan | bootstrap 0/1/0, account 0/3/0, ci-identity 0/3/0; each re-plan "No changes"; CI trust policies unchanged ([p2-03](evidence/p2-03-laptop-tag-applies.txt)) |
| 2-F | Pull request #31: 7 required checks green, plans dev and prod 0 to add, 9 to change ([p2-04](evidence/p2-04-pr-checks-green.png)). **Failure test:** a commit removing `CostCenter` from `envs/dev` turned `checkov` red ("missing or empty tag CostCenter") and disabled merging; reverted ([p2-05](evidence/p2-05-tag-rule-blocks-merge.png), [p2-05b](evidence/p2-05b-tag-rule-failure-log.png)). Merged; the pipeline applied dev automatically and prod after approval | dev and prod 0 added, 9 changed, 0 destroyed ([p2-06](evidence/p2-06-apply-dev-tags.png), [p2-07](evidence/p2-07-apply-run-dev-prod.png), [p2-07b](evidence/p2-07b-prod-approval.png)) |
| 2-G | Coverage after | **21 of 22** (95%); the remaining one is an AWS-made Session Manager record. IAM roles, the OIDC provider and the budget (not listed by the Tagging API) checked directly: 8 of 8 ([p2-08](evidence/p2-08-tag-coverage-after.txt)) |

**Problems and fixes in Phase 2:**

| Problem | Cause | Fix / lesson |
| --- | --- | --- |
| First Checkov test produced no result at all | Checkov loads custom Python checks only from a folder with `__init__.py` | Added it; the tests now fail if the checks do not load |
| Every "should pass" example looked as if the check never ran | `--quiet` hides passed checks in Checkov's output | Test runs without `--quiet` |
| A date from a variable default or a `local` arrived as `1983` | Checkov evaluates `2026-12-31` as arithmetic | `Expiry` must be a literal date, `permanent` or a variable without a default; Lab 2's variable is validated by Terraform at apply |
| Plans for a tag-only change showed 2 bucket policies and 2 IAM trust policies as "updated" | Their policy documents use an ARN of a resource with a pending change, so Terraform could only read them at apply ("known after apply") | Applied anyway after review; at apply Terraform found them identical and skipped them. Proven: re-plans "No changes", live policies unchanged, CloudTrail `UpdateAssumeRolePolicy` 0 events |
| `lab2-checks` failed on PR #31 although no Lab 2 file had changed | The GitHub runner was itself an EC2 instance; Lab 2's app test assumed CI is never on EC2, and the metadata service answered ([p2-04b](evidence/p2-04b-lab2-checks-runner-on-ec2.png)) | Lab 2's app reads the metadata address from `APP_IMDS_URL` (default unchanged on servers); tests use a closed local port, and a new test with a fake IMDSv2 server checks the token-first flow (proven to fail if the token is not sent) |
| `aws login` session expired straight after an apply | Session lifetime | `aws login` again, then the verification ran; the apply itself had completed |

**Known limits:** the rule checks only roots that have a `provider "aws"` block; it checks code, not what exists in AWS. The Tagging API lists only resources that have or had a tag (never-tagged ones, such as default network ACLs, are invisible) and not global IAM resources. The janitor (Phase 5) covers what exists outside Terraform, and should ignore Session Manager session records.

No billable resources were created in this phase; tag changes and the read-only API calls cost nothing.

## 7. Testing and validation

| Test | Expected | Actual | Evidence |
| --- | --- | --- | --- |
| Tag rule on 12 example roots (CI step, real `checkov` command) | 3 pass, 9 fail with the right message | 12/12 | [test](policies/tests/test_required_tags.py), [p2-04](evidence/p2-04-pr-checks-green.png) |
| Same tests with the checks not loaded | all fail | 12/12 fail | Phase 2-C |
| Pull request dropping `CostCenter` from `envs/dev` | `checkov` red, merge disabled | as expected | [p2-05](evidence/p2-05-tag-rule-blocks-merge.png), [p2-05b](evidence/p2-05b-tag-rule-failure-log.png) |
| Tag coverage in AWS before and after | 0% before; all Terraform resources after | 0 of 22, then 21 of 22 (the last not from code) | [p2-02](evidence/p2-02-tag-coverage-before.txt), [p2-08](evidence/p2-08-tag-coverage-after.txt) |
| Tag-only applies change nothing else | re-plans "No changes"; trust policies unchanged | as expected; CloudTrail `UpdateAssumeRolePolicy` 0 | [p2-03](evidence/p2-03-laptop-tag-applies.txt) |

*Planned:* janitor unit tests against mocked AWS in CI; the janitor's first report checked against what actually exists; IAM tag conditions proven with the policy simulator.

## 8. Failure and recovery

*Planned drill:* plant an unattached volume, an unassociated Elastic IP and a log group without retention, all tagged dev; the first run reports them; the second run cleans them up; an identical resource without the dev tag, or with `janitor:keep`, must be left alone.

## 9. Security considerations

*Planned:* the janitor's role can read broadly but delete only resources tagged `Environment=dev`; report-only by default; every action recorded by CloudTrail; no credentials or tokens stored in AWS for reporting.

## 10. Controls and compliance

Implements controls aligned to NIST SP 800-53 Rev. 5 (IDs checked against the OSCAL catalogue, Rev. 5.2.0); full rows in [the control matrix](../../docs/compliance/control-matrix.md#lab-6-finops-cost-guardrails-and-a-cost-janitor).

| Control (plain English) | NIST SP 800-53 Rev. 5 | Phase | Evidence |
| --- | --- | --- | --- |
| Every resource created by code identifies its owner, cost centre and expiry; a change without them cannot merge | CM-8(4) Accountability Information; CM-6 Configuration Settings | 2 | p2-04, p2-05, p2-05b |
| The tag rule is itself tested, including that it fails | SA-11 Developer Testing and Evaluation | 2 | p2-01, rule tests |
| What exists in AWS is measured against the standard, before and after a change | CM-8 System Component Inventory | 2 | p2-02, p2-08 |
| Tag changes to shared and identity resources are planned, reviewed, applied and verified to change nothing else | CM-3(2) Testing, Validation, and Documentation of Changes | 2 | p2-03, p2-06, p2-07, p2-07b |

*Planned:* janitor controls (Phases 5 and 6).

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

| Measure (lab) | Before | After |
| --- | --- | --- |
| Resources listed by the Tagging API with all 8 required tags | 0 of 22 (0%) | 21 of 22 (95%; the last is an AWS-made session record) |
| CI roles and OIDC provider with all 8 tags | 0 of 3 (5 of 8 keys each) | 3 of 3 |
| Terraform roots passing the tag rule | 0 of 6 | 6 of 6, enforced on every pull request |

*More rows from later phases.*

## 14. Lessons learned

- **A rule must be seen to fail.** Two silent failure modes (a checks folder without `__init__.py`; `--quiet` hiding passes) would each have made the rule look fine while checking nothing. The tests now prove both directions (Phase 2).
- **Know how your tool reads values.** Checkov turned a date from a variable into `1983`; the rule now accepts only forms it can read reliably.
- **"Known after apply" is not a change, but prove it.** A tag change made four policies look changed; re-plans, live reads and CloudTrail showed nothing else moved.
- **Tests must not depend on the machine they run on.** A CI runner that was an EC2 instance broke a Lab 2 test that assumed otherwise; the fix also added the missing test of the IMDSv2 path.

## 15. Next

*To be filled in.*
