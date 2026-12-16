# Lab 6: FinOps: Cost Guardrails and a Cost Janitor

> **Status: complete (2026-12-12 to 2026-12-16).** All 7 phases done: design, tag standard and CI tag rule, cost estimate on pull requests, budget alerts and a daily tripwire, cost janitor (report-only), dev-only clean-up with a planted-waste drill, and wrap-up. The janitor stays deployed with clean-up on (Phase 7).
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** cloud spend that nobody notices and nobody owns until the bill arrives: forgotten resources keep billing, untagged resources cannot be traced to an owner, and budget alerts arrive late and do nothing.
- **What this lab built:** a tag standard (`CostCenter`, `Expiry`) enforced by a policy-as-code rule in CI, applied to Lab 1 as well; a cost estimate on every pull request; earlier budget alerts; and a **cost janitor**, a scheduled Python (boto3) Lambda function that finds waste and untagged resources, emails a report and, for dev resources only, cleans up after a grace period.
- **Results (lab measurements):** tag coverage of the resources AWS can list went from **0 of 22 to 21 of 22** (the last is an AWS-made session record); every Terraform root now carries 8 required tags, and a pull request that drops one cannot merge (Phase 2). Every pull request now gets a cost comment: a one-word instance-type change showed as **+$25 a month** before merge (Phase 3). Budget alerts now start at 50%, and a **$1-a-day tripwire** reports a forgotten resource within about a day instead of after 2; the alert email path was proven with a test budget (Phase 4). A **cost janitor** now runs every day in Lambda, report-only: in its first real run it found **4 of 4** planted waste findings exactly as predicted, changed nothing, and emailed a redacted report; its role can only read, proven by 32 IAM simulator tests (Phase 5). With **clean-up switched on**, a planted drill of 6 items on real AWS ended exactly as predicted: the 3 dev waste items were flagged, left alone by the scheduled run 8.5 hours later, and removed by the next one (volume deleted, Elastic IP released, log retention set), while a prod, a `janitor:keep` and an untagged volume were never touched; CloudTrail shows only the janitor's role making the 6 changes (Phase 6). The janitor stays on after the lab, with its own `Expiry` date (2027-05-29) so that it reports itself for review, and every library in its package is now pinned so a rebuild is byte-identical to what runs in AWS (Phase 7).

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

*As built (final, 2026-12-16): clean-up on since 2026-12-14, proven by the drill on 2026-12-16, kept on after the lab (Phase 7).*

```mermaid
flowchart TB
    subgraph gh["GitHub (pull request checks, no AWS credentials)"]
        rule[Tag rule<br/>custom Checkov check]
        tests[Janitor unit tests<br/>mocked AWS]
        cost[Cost estimate comment<br/>Infracost, not required]
    end

    laptop([Laptop: terraform apply]) --> lambda

    subgraph aws["AWS account, us-east-2"]
        sched[EventBridge Scheduler<br/>once a day] --> lambda[Cost janitor<br/>Lambda, Python 3.15, arm64]
        lambda -->|read| apis[EC2, CloudWatch Logs,<br/>Resource Groups Tagging API]
        lambda -->|"clean-up: Environment=dev only, not janitor:keep;<br/>run 1 flags, a run 20 h later acts"| waste[(Waste:<br/>volumes, Elastic IPs,<br/>log groups without retention)]
        lambda --> sns[SNS topic] -->|daily report| mail([Email])
        lambda --> logs[Log group<br/>14-day retention]
        trail[CloudTrail<br/>from Lab 1] -.->|records every change| waste
        budget[Budget from Lab 1<br/>50%, 80%, 100% actual, 100% forecast] --> mail
        daily[Daily tripwire budget<br/>$1 a day] --> mail
    end
```

## 4. Design decisions

| # | Decision | Choice | Why |
| --- | --- | --- | --- |
| D1 | Code location | New folder `labs/06-finops/` (`terraform/` with state key `lab6/terraform.tfstate`, `janitor/`, `docs/adr/`); the budget stays in Lab 1's `envs/account` | Same layout as Lab 2; the existing budget is extended, not duplicated |
| D2 | Who applies | Apply from the laptop; CI runs static checks only (format, validate, Checkov, the tag rule, janitor unit tests, cost estimate), with no AWS plan for Lab 6 | The janitor needs its own IAM role, and letting CI create IAM roles is a privilege-escalation risk; a CI plan would also widen the plan role again. See [ADR-001](docs/adr/ADR-001-laptop-apply-static-ci.md) |
| D3 | Tag standard | Add `CostCenter` (`portfolio-labs`) and `Expiry` (a date for temporary resources, `permanent` for foundations); retrofit Lab 1 through code | Cost ownership needs every resource tagged; a tag-coverage report before and after gives a measurable result |
| D4 | Tag enforcement | Our own policy-as-code rule, run in CI without AWS credentials; tool chosen after a test of how it reads provider `default_tags` | Writing a rule, not only using built-in ones; no plan-role change. See [ADR-002](docs/adr/ADR-002-custom-tag-rule-in-ci.md) |
| D5 | Janitor safety | Report-only by default; clean-up only for `Environment=dev`, after the resource is waste in 2 runs in a row (built as "flagged at least 20 hours ago", Phase 6), and never with `janitor:keep`; delete permissions limited by tag conditions in IAM; log groups get a retention policy, never deleted | Four independent layers, so a bug cannot remove shared or prod resources. See [ADR-003](docs/adr/ADR-003-janitor-safety-model.md) |
| D6 | Reporting | SNS email (address kept in git-ignored `terraform.tfvars`) plus CloudWatch Logs with 14-day retention | No credentials leave AWS; without retention the janitor would report its own log group |
| D7 | Billing features | Budget alerts at 50%, 80% and 100% of actual spend and 100% of forecast on the existing $10 budget, **plus a $1-a-day budget** (revised in Phase 4) | Earlier warning at no cost; a monthly percentage suits steady spend, a daily limit catches a forgotten resource in bursty lab spend |

**Account limitation (checked 2026-12-12).** On this project-based account, **cost allocation tags** and **Cost Anomaly Detection** are not available: the Cost Management menu shows only Cost Explorer, Free Tier and Budgets ([p1-01](evidence/p1-01-cost-management-menu.png)), and their direct links show "This feature is only available in enterprise AWS" ([p1-02](evidence/p1-02-cost-features-enterprise-only.png)). AWS documents both as management-account features. Both are left out; the janitor's tag-coverage report answers "who owns this?" instead.

## 5. Prerequisites

- Lab 1 complete: state bucket, CloudTrail, the budget in `envs/account`, CI roles and pipelines.
- Workstation: Terraform 1.17.2, AWS CLI 2.42.6, Python 3.12 (local tests; the function runs on Lambda's Python 3.15). An Infracost account with a CLI v2 token stored as the repository secret `INFRACOST_CLI_AUTHENTICATION_TOKEN` (Phase 3; nothing installed locally: CI runs Infracost's container). moto 5.2.7 (mocked AWS, tests only); the janitor's packaged libraries are pinned in `janitor/constraints.txt`.

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design and prerequisites: scope, decisions, account checks, prices, README skeleton, ADRs | Complete (2026-12-12) |
| 2 | Tag standard and CI tag rule; Lab 1 retrofit; tag coverage before and after | Complete (2026-12-12) |
| 3 | Cost estimate on pull requests (Infracost) | Complete (2026-12-13) |
| 4 | Budget alerts and a daily tripwire | Complete (2026-12-14) |
| 5 | Cost janitor in report-only mode, with tests and IAM proof | Complete (2026-12-14) |
| 6 | Dev-only clean-up and a planted-waste drill | Complete (2026-12-16) |
| 7 | Wrap-up: keep-or-destroy decision, dependency pinning, README, controls, cost, career outputs | Complete (2026-12-16) |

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

### Phase 3: cost estimate on pull requests

**Goal:** the monthly cost of a change is visible on the pull request, before it is merged, without giving the tool AWS credentials and without letting it block merges.

**How it works:** a new job, `cost-estimate`, in the existing pull request workflow runs Infracost's CI container, pinned by digest. It checks out `main` and the pull request side by side, reads the Terraform code directly (no plan, no state, no AWS credentials) and posts or updates one comment with the monthly difference. [`infracost.yml`](../../infracost.yml) at the repository root lists exactly which roots are priced: Lab 1 `dev` and `prod`, and Lab 2's web tier. Left out are the laptop-only roots (near $0), the modules on their own (priced through the roots) and the tag-rule example roots. [`infracost-usage.yml`](../../infracost-usage.yml) gives small lab values for usage-based prices (load balancer and endpoint traffic) instead of the vendor's defaults of about $5 a month per resource.

| Part | What was done | Result |
| --- | --- | --- |
| 3-A | Design: run inside our own workflow rather than installing the vendor's GitHub App; comment only, **not** a required check; 3 roots; a usage file; compare with our own estimate; a demo change | Agreed. The App was not installed, so no third party holds standing access to the repository |
| 3-B | Re-read the vendor's current documentation and terms; sign-up; token | Free CI/CD tier, 1,000 runs a month. The CLI sends cost-related resource settings, not the plan file, credentials or secrets ([p3-01](evidence/p3-01-infracost-docs-check.txt)). A CLI v2 token named `gha-olaolu-aws-project`, **expiring 2027-03-13** ([p3-02](evidence/p3-02-infracost-cli-v2-token.png)), stored only as a repository secret ([p3-03](evidence/p3-03-github-secret-added.png)) |
| 3-C | Job, config file and usage file written; container pinned to `sha256:ee7fa104…` (tag `2` resolved on 2026-12-13); job permissions `contents: read` and `pull-requests: write` only; checkouts without stored credentials | YAML valid, Checkov 264 + 253 passed / 0 failed, `terraform fmt` clean |
| 3-D | Pull request #33 | 7 required checks green plus `cost-estimate` (not required) ([p3-04](evidence/p3-04-pr-checks.png)); comment: Lab 1 dev and prod **$0**, Lab 2 **$69 a month** if left running ([p3-05](evidence/p3-05-infracost-comment.png)) |
| 3-E | **Demo:** one commit changed Lab 2's default instance type from `t4g.small` to `t4g.medium`; then reverted | Comment updated in place to **"Monthly estimate increased by $25"** (servers $25 → $49, total $69 → $93) ([p3-06](evidence/p3-06-infracost-demo-increase.png)); after the revert, back to $69 ([p3-07](evidence/p3-07-infracost-after-revert.png)) |

**Infracost's figure against our own (Lab 2, per month if running 730 hours):**

| Item | Infracost | Own check (AWS Price List, us-east-2) |
| --- | --- | --- |
| 2 × t4g.small | $25 | 2 × $0.0168/h = $24.53 |
| Application Load Balancer | $16 (+$0.23 LCU) | $0.0225/h = $16.43 |
| 3 interface endpoints | $7 each | $0.01/h each = $7.30 |
| Detailed monitoring, disks, alarm | $4, $1, $0.10 | not in our hourly estimate |
| Load balancer's public IPv4 addresses | **not shown** | 2 × $0.005/h = $7.30 |
| **Total** | **$69** | about $76 |

The line items match the list prices. The gap is the load balancer's public IPv4 addresses, which Infracost does not price: a reviewer reading only the comment would underestimate Lab 2 by about 10%.

**Problems and fixes in Phase 3:**

| Problem | Cause | Fix / lesson |
| --- | --- | --- |
| The token name in my plan (`INFRACOST_API_KEY`) was wrong | Infracost replaced its CLI; the old key now belongs to the "legacy" CLI | Re-read the vendor's documentation before building; the secret is `INFRACOST_CLI_AUTHENTICATION_TOKEN` |
| Finding the right token took three tries | The docs mention "service account token or personal access token" without a menu path; the dashboard says service accounts **cannot** be used by CI, and the user settings offer MCP tokens (for AI clients, acting as the user) | Neither used. The right one is under CLI tokens, **CLI v2 tokens**: made for CI, with an expiry |
| Token name rejected | 30-character limit | `gha-olaolu-aws-project` (same `gha` prefix as the CI roles) |
| The first comment "failed" 47 resources on tags | A vendor **example tagging policy** (a 14-day trial) wanted a `Service` tag and `Environment` = `Dev`/`Stage`/`Prod`, contradicting our standard ([p3-05c](evidence/p3-05c-infracost-tag-policy-conflict.png)) | Disabled in the Infracost dashboard; our own rule (Phase 2) is the only authority on tags |
| I predicted the revert would show "decreased by $25"; it showed "increased by $0.26" | Infracost compares the pull request with `main`, not with the previous commit. `main` had no `infracost.yml`, so its Lab 2 was found automatically and priced without the usage file: +$0.26 is just the usage values, +$25 was the bigger servers on top | Check what a tool compares against before trusting a "difference". The table's "+$68 baseline" also treated Lab 2 as new on this first pull request |

**Known limits:** the comment is not a required check, so a vendor outage cannot block merges, but nothing forces anyone to read it. Public IPv4 is not priced. The comment also carries vendor extras (a CO₂ estimate, a link to their AI agent and leaderboard). Each run is uploaded to Infracost Cloud (acceptable here: the repository is public). Infracost's container and GitHub's short-lived pull request token run together in one job; the digest pin means the container cannot change without a commit here, and secrets are not passed to pull requests from forks. **The token expires on 2027-03-13** and must be renewed before then; when it lapses, the job fails without blocking merges.

No AWS resources were created in this phase.

### Phase 4: budget alerts and a daily tripwire

**Goal:** hear about unexpected spend early, especially a resource someone forgot to destroy, and prove the alert actually reaches the inbox.

**Design re-checked before building.** D7 (Phase 1) planned 50% and 80% alerts on the monthly $10 budget. Asked whether that was really the best approach, I re-checked it against this lab's problem: spend here comes in short sessions, and the real risk is a forgotten resource. A forgotten Lab 2 costs about $2.50 a day, so a 50%-of-$10 alert fires only after about 2 days. A monthly percentage suits steady spend; a **daily budget** fits bursty spend. D7 was revised: the monthly alerts stay as a safety net, and a daily tripwire was added. Rejected alternative: a CloudWatch billing alarm (`EstimatedCharges`), similar in speed but published only in us-east-1, while this account is fixed to us-east-2.

| Part | What was done | Result |
| --- | --- | --- |
| 4-A | Design (above): monthly 50/80/100% actual + 100% forecast; daily $1 budget; email only; prove the email path; no budget by tag | Agreed |
| 4-B | AWS documentation re-read ([p4-01](evidence/p4-01-budgets-docs-check.txt)) | Daily cost budgets supported and free; data "updated up to three times a day", 8–12 hours apart, plus a billing delay, so the tripwire reports within **about 8–24 hours**; up to 10 alerts per budget; actual alerts sent once per budget period (a daily budget re-arms every day); forecasts need about **5 weeks** of usage data |
| 4-C | Code in Lab 1's [`envs/account/budget.tf`](../01-foundation/envs/account/budget.tf) (laptop-only root): 85% alert replaced by 50% and 80%; new `olaolu-aws-project-daily-tripwire` ($1 a day, credits and refunds excluded, email at 100%); a **temporary** $0.10 monthly test budget. Saved plan 2 to add, 1 to change, 0 to destroy; applied after review | Re-plan "No changes"; all alerts `OK` except the test budget, already **`ALARM`** a minute after creation ([p4-02](evidence/p4-02-budgets-applied.txt)) |
| 4-D | Alert email received; test budget removed (plan 0/0/1) | Email from AWS Budgets for the test budget ([p4-03](evidence/p4-03-test-alert-email.png)); console showed it "Exceeded" and the others "OK" ([p4-04](evidence/p4-04-budgets-console.png)); "Apply complete! Resources: 0 added, 0 changed, 1 destroyed", 2 budgets left ([p4-05](evidence/p4-05-test-budget-removed.txt)) |
| 4-E | Pull request #34 | 8 checks green, plans dev and prod "No changes" ([p4-06](evidence/p4-06-pr-checks.png)); the Infracost comment: "3 projects have no cost estimate changes", confirming Phase 3's first-PR effect is gone ([p4-07](evidence/p4-07-infracost-no-change.png), [p4-07b](evidence/p4-07b-infracost-comment-text.txt)) |

**Problems and findings in Phase 4:**

| Problem / finding | Cause | Fix / lesson |
| --- | --- | --- |
| The planned thresholds did not fit the problem | D7 was taken from a standard pattern and not re-checked against bursty session spend | Daily tripwire added. Lesson: at each phase, re-check earlier decisions against the problem, not only against what was agreed |
| My first proof idea (let the daily budget fire on real usage) would likely never fire | Nothing runs on a normal day | A temporary monthly test budget with a $0.10 limit, which December's real usage already exceeded |
| The test alert fired within a minute, not after 8–24 hours | A **new** budget is evaluated against usage already in the billing data | For a resource that is running now, the 8–24 hour delay still applies (the usage must first reach the billing data) |
| The test budget carried `Expiry = permanent` although it lived for 20 minutes | Our tag rule (CKV_OLAOLU_2) forbids a resource from overriding a required tag, so it inherits the root's default | Harmless here (marked TEMPORARY in code, removed the same day). Known limit of the rule; possible fix: allow `Expiry` alone to be set per resource |
| The first apply's "Apply complete" line was not captured | The command kept only the last lines of output | Result proven by the re-plan and AWS reads instead; the second apply's full summary was captured |
| First screenshots showed the account ID (email subject line) and spend amounts | Redaction covered the email body only | Re-redacted: subject, amounts and percentage columns covered |

**Known limits:** the tripwire reports within about 8–24 hours, not immediately; a forgotten resource costing under $1 a day (e.g. an idle Elastic IP, about $0.12) never trips it, which is what the janitor (Phase 5) is for. The forecast alert stays weak until the account has about 5 weeks of usage data. Alerts go to one email address.

No billable resources were created in this phase; budgets and their alerts are free.

### Phase 5: cost janitor, report-only

**Goal:** find waste and untagged resources automatically, every day, and report them, without changing anything yet. Clean-up is Phase 6.

**Design re-checked before building** (decisions P5-1 to P5-8):
- The janitor is still the core: the Phase 4 tripwire never sees waste under $1 a day (an idle Elastic IP is about $0.12). ADR-001 (laptop apply) and ADR-003 (safety model) still hold.
- **New finding type:** snapshots and AMIs older than 14 days, report only. This account's own history: Lab 2 kept 2 images and their snapshots for days.
- **Corrected belief:** `botocore[crt]` is only needed on the laptop (for `aws login`), not in Lambda. And AWS recommends bundling the SDK rather than using the runtime's copy, whose version "depends on the runtime version and your AWS Region". So pinned boto3 is packaged with the function (P5-8). Rejected alternative: the runtime's boto3, which can change under the code and differ from what the tests used.
- **Role narrowed:** the function's role can only read. Adding the `janitor:flagged` tag moves to Phase 6 with the grace period, because report-only code writes nothing (stricter than ADR-003's single step; [ADR-003](docs/adr/ADR-003-janitor-safety-model.md) note added).
- **Grace-period memory** will be a tag on the resource. Rejected alternative: a state file or table, which means more resources and permissions, and the marker isn't visible on the resource itself.

| Part | What was done | Result |
| --- | --- | --- |
| 5-A | Design (above); decisions P5-1 to P5-8 | Agreed |
| 5-B | Documentation and versions re-checked ([p5-01](evidence/p5-01-janitor-docs-check.txt)), including AWS's machine-readable permissions reference | The Phase 1 open item is answered: `ec2:DeleteVolume` and `ec2:ReleaseAddress` support `aws:ResourceTag/…`, and tagging supports `aws:TagKeys`, so ADR-003's IAM layer is possible (proof with the simulator in Phase 6). `python3.15` newest (arm64 supported); boto3 1.44.23, moto 5.2.7; unconfirmed SNS email subscriptions are deleted after 48 hours |
| 5-C | [`janitor/janitor.py`](janitor/janitor.py): 7 read-only finders; `decide()` writes ADR-003 down once (only `Environment=dev`, never `janitor:keep`, only volume/address/log-retention actions, everything else report-only); report with account IDs redacted; the Lambda entry point refuses to run unless `DRY_RUN=true`. 11 tests against **moto** (fake AWS in memory) in [`janitor/tests/`](janitor/tests/test_janitor.py) | 11/11. **Can they fail?** Three deliberate bugs on a scratch copy (prod treated as eligible; a run that writes a tag; `ssm:session` not ignored) were each caught by the right test. First run from the laptop against the real account: **0 findings**, coverage 21 of 21, matching an independent CLI check ([p5-02](evidence/p5-02-janitor-local-run.txt)) |
| 5-D | New CI job `lab6-checks`: Python **3.15** (same as Lambda; `actions/setup-python` pinned by commit), pinned boto3 + moto, no AWS credentials. Pull request #35 | 9 checks green ([p5-03](evidence/p5-03-pr-checks.png)). **Failure test:** a commit making prod "eligible" turned only `lab6-checks` red (`test_prod_and_keep_are_never_eligible`) ([p5-04](evidence/p5-04-lab6-checks-failed.png), [p5-04b](evidence/p5-04b-lab6-checks-failed.png)); reverted, green again ([p5-05](evidence/p5-05-lab6-checks-green-again.png)) |
| 5-E | Terraform root [`terraform/`](terraform/) (state `lab6/terraform.tfstate`, laptop apply): log group (14 days), SNS topic + email subscription, read-only role, Lambda (`python3.15`, arm64, `DRY_RUN=true`), scheduler role (may invoke **only** this function) and a daily schedule at 07:00 UTC. [`build.py`](terraform/build.py) packages the code with pinned boto3; **rebuilt, the zip is byte-identical** (18.2 MB). Checkov 70 passed, 0 failed, 9 skipped with written reasons; tag rule 10/10. Saved plan 9 to add ([p5-06](evidence/p5-06-janitor-plan.txt)), applied after review | Re-plan "No changes"; settings read back from AWS ([p5-07](evidence/p5-07-janitor-apply.txt)). **IAM simulator on the real role: 32 of 32 as expected**: 7 reads allowed in us-east-2 and denied elsewhere; publish and log only to its own topic and group; every delete, release, tag, retention, IAM, Lambda and S3 action denied ([p5-08](evidence/p5-08-janitor-iam-simulator.txt)). Infracost: `lab6-janitor` **+$0.00 a month** ([p5-12](evidence/p5-12-infracost-lab6.png)) |
| 5-F | Planted known waste with the CLI (a dev volume with `Expiry` yesterday, an untagged volume, an empty log group without retention), wrote down the expected report, invoked the function once, then removed the plants | **4 of 4 findings as predicted**, including the predicted miss (below). Status 200 in 8.4 s; nothing changed in AWS (0 `janitor:*` tags, no retention set). Email received with account IDs already redacted by the code ([p5-10](evidence/p5-10-janitor-first-run.txt), [p5-11](evidence/p5-11-janitor-report-email.png)). Plants removed after about 9 minutes; leftover check clean |

**Problems and findings in Phase 5:**

| Problem / finding | Cause | Fix / lesson |
| --- | --- | --- |
| A test failed creating a volume "with no tags" | AWS rejects an **empty** tag list in a create request | Send no tag specification at all for the untagged case |
| A snapshot test counted 1,352 snapshots instead of 1 | moto pre-loads public sample snapshots | Tests check by resource ID, never by count |
| The laptop run failed with `No module named 'tag_coverage'` | Python's isolated mode (`-I`) drops the script's own folder from the import path | Run our own code without `-I`; the Lambda package puts both files in its root |
| CI ran Python 3.15.3 once and 3.15.2 the next time | `python-version: "3.15"` takes whichever patch release the runner has cached | Accepted: Lambda also chooses its own 3.15 patch release |
| An untagged volume was **not** reported as missing tags (predicted before the run) | The Tagging API lists only resources that have, or once had, a tag | Still caught as waste by the volume finder. An untagged resource that is not waste would be invisible to the tag report: per-service tag checks are a possible improvement |
| Other Regions showed **explicit** deny in the simulator, not the implicit deny the role gives | The account-level Organizations policy denies other Regions first | The role's own Region condition tested separately (policy only): allowed in us-east-2, implicit deny in us-west-2. Two independent layers |
| My first expectation was that the real account had log groups without retention | It had no log groups at all | A guess is not a finding; the CLI cross-check showed it |
| P5-5 said "read and flag-tag", but the code built in 5-C writes no tag | I moved the flag to Phase 6 while coding and did not raise it until 5-E | Role built read-only (agreed); lesson: raise a design change when it happens |

**Known limits:** report-only, so the janitor saves nothing on its own yet (Phase 6). The report wording says "Phase 6 would:"; it will be changed with the Phase 6 code rather than with an extra apply now. Boto3 and botocore are pinned exactly, but 5 small libraries they depend on are only bounded by boto3's version ranges (this did change a rebuild; all 7 pinned in Phase 7). The Tagging API blind spot above. One email address receives the report.

Billable resources: the janitor itself (about $0 a month: 1 run of about 8.5 s a day, a few KB of logs) and the planted volumes for about 9 minutes (a fraction of a cent).

### Phase 6: dev-only clean-up and a planted-waste drill

**Goal:** let the janitor remove dev waste on its own, safely, and prove on real AWS that it removes exactly what it should and nothing else.

**Design re-checked before building** (decisions P6-1 to P6-6):
- ADR-003's layers still hold: a mode switch, dev only, a grace period, an opt-out tag, and IAM limits on top of the code. The Tagging API blind spot (Phase 5) does not matter here, because the clean-up finders ask EC2 and CloudWatch Logs directly.
- **"Waste in 2 runs in a row" became "flagged at least 20 hours ago".** The first run tags the resource `janitor:flagged=<time>`; a later run acts only when the flag is 20 hours old. Counting runs would let a retry or an on-demand run a few minutes later meet the rule; a time cannot be met early.
- **New gap found in design: stale flags.** A volume flagged in January, then attached, then detached again in March would be deleted at once under its old flag. So any flag on something that is no longer eligible waste is removed, and a new grace period starts. Rejected alternative: ignore flags older than N days (simpler, but still unsafe inside the window).
- **How clean-up is switched on:** a Terraform variable, `cleanup_enabled`, sets `DRY_RUN=false` **and** creates the clean-up policy; switched off, the policy does not exist at all. Changed by pull request and laptop apply (ADR-001). The code's own default stays report-only. Rejected alternative: changing the setting in the console (no review, and code and AWS would drift apart).
- **Drill timing:** the clean-up must be done by the next-but-one **scheduled** run, not by faking the time on the same day. Rejected alternative: a fake clock (that proves the code, which the unit tests already do, not the real grace period).
- **After the drill, clean-up stays on** (Phase 7 decides whether the janitor is kept). Rejected alternative: back to report-only, which would prove nothing day to day.
- **Not changed:** volumes are deleted without a snapshot first. A production janitor might keep a final snapshot; here it would create the very waste the janitor reports.

| Part | What was done | Result |
| --- | --- | --- |
| 6-A | Design (above); decisions P6-1 to P6-6 | Agreed |
| 6-B | [`janitor/janitor.py`](janitor/janitor.py): `act()` adds the flag, waits 20 hours, then deletes the volume, releases the Elastic IP or sets 14-day retention on the log group (never deletes a log group); removes stale flags; treats an unreadable flag as no flag (the grace period restarts); reports a failed action and carries on with the rest. `DRY_RUN` must be exactly `true` or `false`; anything else is refused. Report lines now end "Clean-up: …" (the Phase 5 wording "Phase 6 would:" is gone). On the laptop the code is always report-only. 10 new tests with a **fake clock** (21 in total) | 21/21. Run 1 flags only the 3 dev items; at 19 h 59 min it waits; at 20 h it cleans exactly 3 while a prod, a `janitor:keep` and an untagged volume survive; report-only mode writes nothing; a flag on a volume that was attached is removed, and when it is detached 30 days later it gets a **new** grace period. **5 deliberate bugs** (no grace period, stale flags never removed, report-only still cleaning, a bad flag read as very old, `janitor:keep` ignored) were each caught |
| 6-C | [`terraform/`](terraform/): variable `cleanup_enabled` (default `true`) and a second inline policy, `cleanup-dev-only`, created only when it is `true`. Delete volume, release address and set retention **only on resources tagged `Environment=dev`**; adding a tag only on dev resources and **only the key `janitor:flagged`**; removing a tag only that key, on any resource (so a resource retagged to prod still loses an old flag). Condition keys checked in AWS's service reference. Checkov 73 passed, 0 failed, 9 skipped (as before); tag rule 11/11; package rebuilt byte-identical. Saved plan: 1 to add, 1 to change (the function: new code, `DRY_RUN` `true` → `false`); applied after review | **IAM simulator on the exact policy from the saved plan, before the apply: 30 of 30 as expected** (9 allowed, 21 denied), then **30 of 30 on the real role** after the apply. Denied include prod, untagged and `Dev` (capital D) resources, any other tag key, adding or removing `janitor:keep`, removing all tags at once, deleting a log group or a snapshot, terminating an instance, and us-east-1 ([p6-01](evidence/p6-01-cleanup-policy-simulator.txt)). Re-plan "No changes" |
| 6-D | Planted 6 items with the CLI: 3 that should go (a dev volume, a dev Elastic IP, a dev log group without retention) and 3 that must stay (a prod volume, a dev volume with `janitor:keep`, an untagged volume). Wrote down the expected result, then ran the function once on demand | **As predicted:** 6 findings, 0 cleaned, 0 failed; the 3 dev items flagged ("clean-up from 2026-12-15 18:25 UTC at the earliest"), the other 3 reported only. Read back from AWS: flag tags on the 3 dev items only, nothing deleted, the log group still without retention ([p6-02](evidence/p6-02-run1-flagged-email.png)) |
| 6-E | Waited for the two scheduled runs, then checked AWS and CloudTrail directly instead of trusting the janitor's own report; removed the 3 survivors and the log group by hand; leftover check | **2026-12-15 07:00 UTC** (8.5 hours after the flag): 3 dev items "waiting: grace period until 2026-12-15 18:25 UTC", nothing cleaned ([p6-03](evidence/p6-03-scheduled-run-waiting-email.png)). **2026-12-16 07:00 UTC** (32.6 hours after): "6 finding(s), **3 cleaned, 0 failed**" ([p6-04](evidence/p6-04-scheduled-run-cleaned-email.png)). Read back: dev volume gone, 0 Elastic IPs, log group kept with 14-day retention; prod, `janitor:keep` and untagged volumes still there, never flagged. **CloudTrail: exactly 6 changes, all by the janitor's role, all successful**: 3 tag calls (key `janitor:flagged` only) at the first run, then `DeleteVolume`, `ReleaseAddress` and `PutRetentionPolicy` at 07:00:43; no tag removals, no log group deletion, no denied calls ([p6-05](evidence/p6-05-drill-result-cloudtrail.txt)). After removal: 0 volumes, Elastic IPs, instances, snapshots and images; only the janitor's log group; janitor still on ([p6-06](evidence/p6-06-drill-cleanup-leftover-check.txt)) |
| 6-F | Docs, controls and evidence; pull request #36 | 9 checks green, including the required `lab6-checks` (the 21 tests) ([p6-07](evidence/p6-07-pr-checks.png)); plans dev and prod "No changes"; Infracost: `lab6-janitor` +$0 (the new clean-up policy is free) |

**Problems and findings in Phase 6:**

| Problem / finding | Cause | Fix / lesson |
| --- | --- | --- |
| "Only the `janitor:flagged` key" could have allowed removing **every** tag | `DeleteTags` without a tag list deletes all of a resource's tags; then `aws:TagKeys` is absent, and IAM's "for all values" test is **true** when there are no values | A `Null` condition makes the key mandatory. Proven: with it removed, the simulator **allows** "delete all tags on a prod volume" ([p6-01](evidence/p6-01-cleanup-policy-simulator.txt)) |
| On the real role, 6 of 30 simulator cases (all EC2, all expected "allowed") came back as **explicit** deny | The account's Organizations policy denies EC2 actions when the Region is unknown, and the simulator sends no Region unless told (`AllowedByOrganizations: false`). The draft policy, tested alone, had passed | Region given in every case, taken from the resource's ARN: 30 of 30 on both. A real API call always carries its Region. Lesson: an explicit deny cannot come from a policy without Deny statements, so look above the role |
| One of the 5 deliberate bugs first "passed" | My script changed nothing: the text it looked for appeared twice in the file, so it refused | Re-done with a unique match: 10 tests failed. A deliberate bug that was never applied looks exactly like a test that cannot fail |
| A moto test crashed detaching a volume | moto needs the instance ID for `DetachVolume`; real AWS does not | Test passes the instance ID |
| `aws login` session expired before the first AWS step | Session lifetime | Logged in again; nothing had run against AWS |

**Known limits:** the janitor cleans only 3 kinds of waste; instances, snapshots, images and expired resources stay report-only. The run that acts does not remove its own flag: the cleaned log group still carried `janitor:flagged` until the next run would remove it as stale (harmless, but one run later than it could be). A wrong `Environment=dev` tag on a resource someone still needs would let it be cleaned after 20 hours (the `janitor:keep` tag and the daily email are the safeguards). The grace period is measured from the flag, so a resource can be up to about a day older than 20 hours when it goes (runs are daily). Volumes are deleted without a final snapshot.

Billable resources in this phase: one Elastic IP for about 32.6 hours (planted 2026-12-14 22:25 UTC, released by the janitor 2026-12-16 07:00 UTC) and 4 planted 1 GB volumes for up to 36.5 hours (the 3 survivors were removed by hand at 10:55 UTC). About $0.17 at list prices, within the Phase 1 estimate of about $0.25.

### Phase 7: wrap-up

**Goal:** decide what stays in AWS, close what the earlier phases left open, and finish the write-up.

**Decisions re-checked before acting** (P7-1 to P7-5):
- **The janitor stays, with clean-up on** (P7-1). It costs about $0 a month, keeps protecting the account in later labs, and is a live system to show. Rejected alternatives: back to report-only (it would then remove nothing, which is the point of the lab) and destroy (no protection, nothing to show).
- **Its own `Expiry` becomes `2027-05-29`** (P7-2), the day the Free plan ends, instead of `permanent`. The janitor already reports any passed `Expiry`, so on that day it names its own 5 resources in its email: a review prompt that needs nothing new. Rejected alternative: keep `permanent` (nothing ever prompts a review).
- **The daily email stays, even with 0 findings.** It is a heartbeat: if it came only when there were findings, a broken janitor would look exactly like a clean account.
- **Known limits are documented, not fixed now** (P7-3), except one that turned out to matter (below). Rejected alternative: fix them all in the wrap-up (another round of code, tests, apply and PR for each).

| Part | What was done | Result |
| --- | --- | --- |
| 7-A | Design (above); decisions P7-1 to P7-5 | Agreed |
| 7-B | Rebuilt the package before the `Expiry` change, as the session checklist says | **The rebuild was not byte-identical** to the deployed package, although the janitor's code had not changed: `urllib3` had moved from 2.8.0 to 2.8.1 (only boto3 and botocore were pinned). Downloaded the deployed package (read-only) and compared the two to find it. **Fix:** [`janitor/constraints.txt`](janitor/constraints.txt) pins all 7 packaged libraries at their deployed versions; `requirements.txt` refers to it with `-c`. Two rebuilds: sha256 `59c22d85…`, identical to the deployed package. 21 tests pass with the pinned versions |
| 7-B | `Expiry = "2027-05-29"` in [`terraform/providers.tf`](terraform/providers.tf); saved plan, laptop apply | Plan 0 to add, 6 to change, 0 to destroy (tags only; the `report-only` policy shown "known after apply"); **apply 0/5/0**, the policy skipped as identical; re-plan "No changes". Read back: `Expiry` 2027-05-29 on the function, both roles, the topic and the log group; function code (`CodeSha256`) and `DRY_RUN=false` unchanged; the 3 inline policies' fingerprints unchanged; CloudTrail: 2 `TagRole`, 0 `PutRolePolicy` ([p7-01](evidence/p7-01-expiry-tag-apply.txt)) |
| 7-B | Private Cost Explorer check (console), 2026-12-12 to 2026-12-16, daily, by service | Nothing unexpected; published as "Within the Free plan credit" (section 11) |
| 7-C | README completed, control matrix (6.17), cost log, root README | This section; sections 11 to 15 |
| 7-D | Pull request #37 | 9 checks green, including `lab6-checks` installing through the new constraints file ([p7-02](evidence/p7-02-pr-checks.png)); plans dev and prod "No changes"; Infracost: "4 projects have no cost estimate changes" |

**Problems and findings in Phase 7:**

| Problem / finding | Cause | Fix / lesson |
| --- | --- | --- |
| The "reproducible" build stopped reproducing | `urllib3` was only bounded by botocore's version range, and a new release came out between builds; a plan would have proposed a Lambda code update for a tag-only change | All 7 libraries pinned in a constraints file. Lesson: a reproducible build needs every input pinned, not only the ones you chose |
| Listing the 7 versions in `requirements.txt` still changed the zip | pip writes an empty `REQUESTED` marker for each package named in the requirements, so 6 extra files appeared | A constraints file pins versions without naming packages for install; undone and replaced. `build.py` unchanged |
| `build.py` failed with the system Python | The system Python has no `pip`; earlier builds used a virtual environment | Build with the virtual environment's Python (session checklist) |
| CloudTrail showed 0 `TagRole` events straight after the apply | CloudTrail delivers events a few minutes late | Checked again 8 minutes later: 2 `TagRole`, 0 `PutRolePolicy`. A "0" only counts once the expected events have arrived |

## 7. Testing and validation

| Test | Expected | Actual | Evidence |
| --- | --- | --- | --- |
| Tag rule on 12 example roots (CI step, real `checkov` command) | 3 pass, 9 fail with the right message | 12/12 | [test](policies/tests/test_required_tags.py), [p2-04](evidence/p2-04-pr-checks-green.png) |
| Same tests with the checks not loaded | all fail | 12/12 fail | Phase 2-C |
| Pull request dropping `CostCenter` from `envs/dev` | `checkov` red, merge disabled | as expected | [p2-05](evidence/p2-05-tag-rule-blocks-merge.png), [p2-05b](evidence/p2-05b-tag-rule-failure-log.png) |
| Tag coverage in AWS before and after | 0% before; all Terraform resources after | 0 of 22, then 21 of 22 (the last not from code) | [p2-02](evidence/p2-02-tag-coverage-before.txt), [p2-08](evidence/p2-08-tag-coverage-after.txt) |
| Tag-only applies change nothing else | re-plans "No changes"; trust policies unchanged | as expected; CloudTrail `UpdateAssumeRolePolicy` 0 | [p2-03](evidence/p2-03-laptop-tag-applies.txt) |
| Cost comment on a pull request | comment posted, all required checks still green | Lab 1 $0, Lab 2 $69 a month | [p3-04](evidence/p3-04-pr-checks.png), [p3-05](evidence/p3-05-infracost-comment.png) |
| Instance type `t4g.small` → `t4g.medium` (demo) | about +$25 a month (2 × $0.0168/h × 730 h) | "increased by $25"; back after the revert | [p3-06](evidence/p3-06-infracost-demo-increase.png), [p3-07](evidence/p3-07-infracost-after-revert.png) |
| Infracost's Lab 2 figure against our list prices | line items match | match; public IPv4 ($7.30 a month) not priced | Phase 3 |
| Budget alert email path (temporary $0.10 test budget) | email from AWS Budgets | received; alert state `ALARM` a minute after creation | [p4-02](evidence/p4-02-budgets-applied.txt), [p4-03](evidence/p4-03-test-alert-email.png) |
| Budgets after the change | monthly 50/80/100% actual + 100% forecast; daily $1 at 100%; test budget removed | as expected; re-plans "No changes" | [p4-04](evidence/p4-04-budgets-console.png), [p4-05](evidence/p4-05-test-budget-removed.txt) |
| Cost comment on a pull request with no priced change | no cost change | "3 projects have no cost estimate changes" | [p4-07b](evidence/p4-07b-infracost-comment-text.txt) |

| Janitor unit tests against moto, in CI on Python 3.15 | all pass | 11/11 | [tests](janitor/tests/test_janitor.py), [p5-03](evidence/p5-03-pr-checks.png) |
| The same tests with 3 deliberate bugs (scratch copy) | each caught | 3 of 3, each by the right test | Phase 5-C |
| A commit making prod "eligible" for clean-up | `lab6-checks` red, all other checks green | as expected; green again after the revert | [p5-04](evidence/p5-04-lab6-checks-failed.png), [p5-04b](evidence/p5-04b-lab6-checks-failed.png), [p5-05](evidence/p5-05-lab6-checks-green-again.png) |
| The janitor's Lambda package rebuilt | byte-identical zip | same SHA-256 | Phase 5-E |
| Janitor role in the IAM simulator | reads allowed only in us-east-2; every change denied | 32 of 32; the role's Region condition also tested alone | [p5-08](evidence/p5-08-janitor-iam-simulator.txt) |
| First real run, empty account | no findings, matching a CLI check | 0 findings, coverage 21 of 21 | [p5-02](evidence/p5-02-janitor-local-run.txt) |
| First Lambda run with 3 planted items | 4 findings written down beforehand; nothing changed; email | 4 of 4; nothing changed; email received, redacted | [p5-10](evidence/p5-10-janitor-first-run.txt), [p5-11](evidence/p5-11-janitor-report-email.png) |

| Janitor tests with clean-up, fake clock (CI, Python 3.15) | all pass | 21/21 | [tests](janitor/tests/test_janitor.py) |
| The same tests with 5 deliberate clean-up bugs (scratch copy) | each caught | 5 of 5 | Phase 6-B |
| Clean-up policy in the IAM simulator, **before** apply (policy taken from the saved plan) | 9 allowed, 21 denied | 30 of 30 | [p6-01](evidence/p6-01-cleanup-policy-simulator.txt) |
| The same policy without its `Null` condition | "delete all tags on a prod volume" allowed (the trap is real) | allowed | [p6-01](evidence/p6-01-cleanup-policy-simulator.txt) |
| Clean-up policy on the real role, after apply | same 30 cases | 30 of 30 (with the Region given; see Phase 6 problems) | [p6-01](evidence/p6-01-cleanup-policy-simulator.txt) |
| Drill run 1 (on demand, clean-up on), 6 planted items | 6 findings; 3 dev items flagged; nothing deleted | as expected; read back from AWS | [p6-02](evidence/p6-02-run1-flagged-email.png) |
| Scheduled run 8.5 hours after the flag | 3 dev items "waiting"; nothing cleaned | as expected | [p6-03](evidence/p6-03-scheduled-run-waiting-email.png) |
| Scheduled run 32.6 hours after the flag | exactly 3 cleaned, 0 failed; prod, `janitor:keep` and untagged volumes still there | as expected; read back from AWS | [p6-04](evidence/p6-04-scheduled-run-cleaned-email.png), [p6-05](evidence/p6-05-drill-result-cloudtrail.txt) |
| CloudTrail after the clean-up | the 3 flags and 3 actions, made by the janitor's role; nothing else | 6 of 6, all successful; no tag removal, no log group deletion, no denied call | [p6-05](evidence/p6-05-drill-result-cloudtrail.txt) |
| Leftover check after removing the survivors | nothing left from the drill | 0 volumes, Elastic IPs, instances, snapshots, images; only the janitor's log group | [p6-06](evidence/p6-06-drill-cleanup-leftover-check.txt) |

| Rebuild with all 7 libraries pinned (Phase 7) | byte-identical to the deployed package | sha256 `59c22d85…` twice; 21 tests pass | [p7-01](evidence/p7-01-expiry-tag-apply.txt) |
| `Expiry` change, tags only (Phase 7) | 0/6/0 plan; nothing else changes | apply 0/5/0; re-plan "No changes"; code, mode and policies unchanged; CloudTrail 2 `TagRole`, 0 `PutRolePolicy` | [p7-01](evidence/p7-01-expiry-tag-apply.txt) |

## 8. Failure and recovery

**Planted-waste drill (Phase 6):** an unattached volume, an unassociated Elastic IP and a log group without retention, all tagged dev, plus three volumes that must be left alone (prod, `janitor:keep`, untagged). Run 1 flagged exactly the 3 dev items and changed nothing else; the scheduled run 8.5 hours later waited; the next one, 32.6 hours after the flag, removed exactly the 3 dev items, and the 3 others were never touched (section 7). **Recovery:** a mistaken clean-up is stopped by adding `janitor:keep` (any time before the grace period ends) or by switching clean-up off with `cleanup_enabled = false`, which removes the permission itself. A deleted volume cannot be recovered (no final snapshot, a known limit).

## 9. Security considerations

**Built (Phase 5):** the janitor's role can only read (EC2, CloudWatch Logs and the Tagging API, in us-east-2), write its own logs and publish to its own topic; 32 simulator tests prove it. Two layers keep it in one Region: its own condition and the account-level Organizations policy. The code refuses to run unless `DRY_RUN=true`. The scheduler's role may invoke only the janitor, not any function (AWS's example allows all). Both roles trust their AWS service only for this account (`aws:SourceAccount`). No credentials or tokens are stored: the report goes by SNS, and the email address stays in a git-ignored file. The report redacts account IDs itself. Lambda's package carries pinned, reviewed code; CI tests it on the same Python version.
**Built (Phase 6):** clean-up permissions sit in a separate policy that exists only while clean-up is switched on. Delete, release and retention changes are allowed only on resources tagged `Environment=dev`; the janitor may add only the `janitor:flagged` tag, only on dev resources, and remove only that tag, so it can never add or remove `janitor:keep`, change `Environment` or wipe a resource's tags. 30 simulator cases prove it before and after the apply. The code applies the same rules a second time (`decide()`), and only after a 20-hour grace period. CloudTrail recorded every change the janitor made, under its own role name, so each deletion can be traced to it ([p6-05](evidence/p6-05-drill-result-cloudtrail.txt)).

**Built (Phase 7):** every library in the Lambda package is pinned to an exact version, so what is tested is what is deployed, and a dependency changes only through a reviewed pull request. The janitor carries a real `Expiry` date, so it reports itself for review before the Free plan ends. (Since Phase 6 the code accepts `DRY_RUN` set to exactly `true` or `false`; the Phase 5 note above describes report-only mode.)

## 10. Controls and compliance

Implements controls aligned to NIST SP 800-53 Rev. 5 (IDs checked against the OSCAL catalogue, Rev. 5.2.0); full rows in [the control matrix](../../docs/compliance/control-matrix.md#lab-6-finops-cost-guardrails-and-a-cost-janitor).

| Control (plain English) | NIST SP 800-53 Rev. 5 | Phase | Evidence |
| --- | --- | --- | --- |
| Every resource created by code identifies its owner, cost centre and expiry; a change without them cannot merge | CM-8(4) Accountability Information; CM-6 Configuration Settings | 2 | p2-04, p2-05, p2-05b |
| The tag rule is itself tested, including that it fails | SA-11 Developer Testing and Evaluation | 2 | p2-01, rule tests |
| What exists in AWS is measured against the standard, before and after a change | CM-8 System Component Inventory | 2 | p2-02, p2-08 |
| Tag changes to shared and identity resources are planned, reviewed, applied and verified to change nothing else | CM-3(2) Testing, Validation, and Documentation of Changes | 2 | p2-03, p2-06, p2-07, p2-07b |
| The cost impact of a change is shown on the pull request before merge (NIST's CM-4 covers security and privacy impact; cost is an extension of the same practice) | CM-4 Impact Analyses | 3 | p3-05, p3-06, p3-07 |
| An external service is used with limits: no AWS credentials, a CI-only token with an expiry, image pinned by digest, not able to block merges, data sent documented | SA-9 External System Services | 3 | p3-01, p3-02, p3-03, p3-04 |
| Spend is monitored against defined limits (monthly 50/80/100% and forecast; $1 a day), with alerts proven to arrive | CA-7 Continuous Monitoring (spend as an organisation-defined metric) | 4 | p4-02, p4-03, p4-04, p4-05 |

| Whether what exists still meets the tag and expiry standard is checked automatically every day | CM-8(2) Automated Maintenance | 5 | p5-02, p5-10, p5-11 |
| Waste (unattached volumes, idle IPs, logs kept forever, old images, long-stopped servers) is monitored daily and reported | CA-7 Continuous Monitoring (waste as an organisation-defined metric) | 5 | p5-10, p5-11 |
| The janitor and its scheduler get only the access they need, proven with the IAM simulator | AC-6 Least Privilege | 5 | p5-08 |
| The janitor's safety rules are tested in CI, and the test is shown to fail on a dangerous change | SA-11 Developer Testing and Evaluation | 5 | p5-03, p5-04, p5-04b, p5-05 |

| Clean-up permissions reach only dev-tagged waste and only the janitor's own flag tag, and exist only while clean-up is on | AC-6 Least Privilege; AC-3(13) Attribute-based Access Control | 6 | p6-01 |
| Automatic changes are restricted: switched on only by a reviewed change, dev only, opt-out tag honoured, 20-hour grace period, email to a person | CM-5 Access Restrictions for Change | 6 | p6-01, p6-02 |
| The clean-up rules are tested with a fake clock, and the tests catch 5 deliberate dangerous bugs | SA-11 Developer Testing and Evaluation | 6 | janitor tests |

| Automatic clean-up was proven on real AWS before being left on: predicted, then observed across two scheduled runs, with resources that had to survive | CM-3(2) Testing, Validation, and Documentation of Changes | 6 | p6-02, p6-03, p6-04, p6-05 |
| Every change the janitor makes is recorded under its own identity | AU-12 Audit Record Generation (the Lab 1 trail) | 6 | p6-05 |
| The deployed janitor package is a reproducible baseline: every library pinned, a rebuild byte-identical to what runs in AWS | CM-2 Baseline Configuration | 7 | p7-01 |

## 11. Cost by design

List prices verified with the AWS Price List API for us-east-2 on 2026-12-12 ([p1-03](evidence/p1-03-price-list-check.txt)):

| Item | Price | Lab use | Estimate |
| --- | --- | --- | --- |
| Lambda (arm64) | $0.20 per million requests; $0.0000133334 per GB-second | 1 run a day, 8.4 s at 256 MB (measured) | under $0.01 per month; Infracost: $0.00 |
| EventBridge Scheduler | 14 million invocations per month free, then $1.00 per million | 30 a month | $0 |
| SNS email | first 1,000 per month free, then $2.00 per 100,000 | about 30 a month | $0 |
| CloudWatch Logs | $0.50 per GB ingested; $0.03 per GB-month stored | a few KB a day, 14-day retention | under $0.01 per month |
| AWS Budgets alerts | free (budgets without actions) | 4 alerts on the monthly budget, 1 on the daily budget; a test budget for 20 minutes | $0 |
| Planted gp3 volumes | $0.08 per GB-month | Phase 5: 2 × 1 GB for about 9 minutes; Phase 6: 4 × 1 GB for about 1.5 days | a fraction of a cent; about $0.01 |
| Planted idle Elastic IP | $0.005 per hour | Phase 6: about 33 hours (planted 22:25 UTC, released by the 07:00 UTC run two days later) | about $0.17 |

| Infracost CI/CD | free tier, 1,000 runs a month | one run per pull request push | $0 |

**Costs deliberately avoided:** a planted NAT gateway ($0.045 per hour plus $0.045 per GB); the Cost Explorer API ($0.01 per request; the console is used instead).
**Hidden costs:** an idle Elastic IP bills every hour it exists; log groups without retention keep data, and bill for it, forever.
**Actual spend:** Within the Free plan credit (Cost Explorer checked 2026-12-16). Estimates: about $0.17 for the Phase 6 drill (almost all the Elastic IP), a fraction of a cent for the Phase 5 plants, and about $0 a month for the janitor; details in [the cost log](../../docs/cost-log.md).

## 12. Cleanup

**Phase 5:** the 3 planted items were removed about 9 minutes after creation; a leftover check found 0 volumes, Elastic IPs, instances and snapshots, and only the janitor's own log group ([p5-10](evidence/p5-10-janitor-first-run.txt)). **Phase 6:** the janitor removed the 3 dev items itself; the 3 survivors and the log group were removed by hand after the checks; leftover check: 0 volumes, Elastic IPs, instances, snapshots and images, only the janitor's log group, no `janitor:flagged` tags ([p6-06](evidence/p6-06-drill-cleanup-leftover-check.txt)). **End of the lab (Phase 7): the janitor is kept** (P7-1), with clean-up on and `Expiry = 2027-05-29`. What stays in AWS: the janitor (Lambda function, schedule, SNS topic and subscription, log group, 2 IAM roles), the daily tripwire budget, and tags on Lab 1 resources; all about $0 a month. Nothing planted remains. **To remove the janitor later:** `python3 build.py` (with the virtual environment), then in `labs/06-finops/terraform` `terraform plan -destroy -out=tfplan`, review, `terraform apply tfplan`, then check `terraform state list` is empty and no log group, role or topic named `olaolu-aws-project-cost-janitor*` remains. To keep it but stop clean-up: `cleanup_enabled = false` (removes the clean-up policy and sets `DRY_RUN=true`).

## 13. Results: before and after

| Measure (lab) | Before | After |
| --- | --- | --- |
| Resources listed by the Tagging API with all 8 required tags | 0 of 22 (0%) | 21 of 22 (95%; the last is an AWS-made session record) |
| CI roles and OIDC provider with all 8 tags | 0 of 3 (5 of 8 keys each) | 3 of 3 |
| Terraform roots passing the tag rule | 0 of 6 | 6 of 6, enforced on every pull request |
| Cost of a change visible before merge | no (cost known only from Cost Explorer, after the spend) | every pull request: a one-word instance change showed as +$25 a month |
| First budget warning | at 85% of $10 | at 50% of $10, plus any day over $1 |
| Time to hear about a forgotten Lab 2 (about $2.50 a day), from documented Budgets timing | about 3 days (85% of $10) | about 8–24 hours (daily tripwire) |
| Budget alert email path tested | never | proven (test budget, email received) |
| Waste found automatically | never (a manual 15-category check after each Lab 2 session) | every day at 07:00 UTC; first real run found 4 of 4 planted findings |
| Janitor role's permission to change anything | (did not exist) | none: 32 of 32 simulator tests as expected |
| Dev waste removed automatically | never (by hand, if someone remembered) | flagged on the first run, removed by the scheduled run after a 20-hour grace period: 3 of 3 in the drill |
| Resources that must not be removed (prod, `janitor:keep`, untagged) | (no clean-up existed) | 3 of 3 untouched in the drill; 21 of 21 deny cases in the simulator |
| Who can see what the janitor did | (nothing to see) | every change in CloudTrail under the janitor's role, plus a daily email |

| Janitor package rebuilt from the repository | not reproducible (a helper library had moved) | byte-identical to the deployed package; every library pinned |

**Summary.** Lab 6 turned cost from something checked after the bill into guardrails at three points: before merge (tags enforced by a custom CI rule, a cost comment on every pull request), while running (budget alerts from 50% and a $1-a-day tripwire), and every day after (a janitor that reports waste and removes dev waste on its own). Each guardrail was shown to work by making it fire: a pull request blocked, a cost increase shown, an alert email received, planted waste found and then removed, while resources that had to stay were left alone.

## 14. Lessons learned

- **A rule must be seen to fail.** Two silent failure modes (a checks folder without `__init__.py`; `--quiet` hiding passes) would each have made the rule look fine while checking nothing. The tests now prove both directions (Phase 2).
- **Know how your tool reads values.** Checkov turned a date from a variable into `1983`; the rule now accepts only forms it can read reliably.
- **"Known after apply" is not a change, but prove it.** A tag change made four policies look changed; re-plans, live reads and CloudTrail showed nothing else moved.
- **Tests must not depend on the machine they run on.** A CI runner that was an EC2 instance broke a Lab 2 test that assumed otherwise; the fix also added the missing test of the IMDSv2 path.
- **Re-read a vendor's docs on the day you build.** The CLI, the token name and the recommended setup had all changed since the plan was written (Phase 3).
- **Know what a tool compares against.** Infracost diffs against `main`, not the previous commit; my prediction for the revert was wrong until I read it that way.
- **A cost tool is an estimate, not a bill.** Infracost matched list prices line by line but left out public IPv4, about 10% of Lab 2.
- **Re-check an earlier decision against the problem, not only against what was agreed.** Monthly percentage alerts were the standard pattern; this lab's spend is bursty, so a daily tripwire fits better (Phase 4).
- **An alert that has never fired is an assumption.** A 20-minute test budget proved the email path end to end.
- **An empty result proves little.** The janitor's first real run found nothing, which was true; only planted waste, with the expected report written down first, showed that it detects anything (Phase 5).
- **Predict the blind spot, then watch for it.** The untagged volume was missing from the tag report exactly as predicted; knowing a tool's limit in advance turns it from a surprise into a documented gap.
- **Tests that only pass are half a test.** Three deliberate bugs and a red CI run showed the janitor's tests can fail on the things that matter.
- **Check that a deliberate bug was actually applied.** One of the Phase 6 mutations silently changed nothing and the tests "passed"; it looked exactly like a test that cannot fail (Phase 6).
- **"Only this tag key" needs a `Null` condition.** IAM's "for all values" is true when there are no values, so a delete-tags call with no list would have wiped every tag on a prod volume. The simulator showed the trap before AWS did.
- **An explicit deny you didn't write comes from above.** The real role's surprise denies came from the account's organisation policy, not the role; the simulator needs the Region to answer like a real call.
- **Trust the system, not the tool's own report.** The janitor's email said "3 cleaned"; AWS read-backs and CloudTrail showed what actually changed, and who changed it.
- **A grace period is a time, not a count.** Counting runs can be met early by a retry; a timestamp on the resource cannot.
- **A reproducible build needs every input pinned.** Pinning only the library I chose left a dependency free to move; the rebuild drifted with no code change (Phase 7). A constraints file pins everything without changing what pip installs.
- **A zero only counts once the expected events have arrived.** CloudTrail showed no IAM events straight after the apply; the right check was to wait until the 2 expected tag events appeared, then count the unexpected ones.

## 15. Next

**Lab 6 is complete.** Possible improvements, not built: remove the flag in the same run that acts; per-service tag checks for resources that were never tagged (the Tagging API cannot see them); a CloudWatch alarm on janitor errors or "FAILED" lines; an optional final snapshot before a volume is deleted; allowing `Expiry` alone to be set per resource in the tag rule; cost allocation tags and anomaly detection if the account moves to enterprise AWS. **Reminders:** renew the Infracost token before 2027-03-13; on 2027-05-29 the janitor reports its own `Expiry`: decide keep or destroy before the Free plan ends. **Next lab:** Lab 3 (Kubernetes on a local kind cluster), or the account decision for Labs 5 and 7.
