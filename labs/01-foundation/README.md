# Lab 1: Terraform Foundation and Keyless CI/CD

> **Status: complete (2026-12-04).** Eight phases: account security, workstation setup, Terraform remote state in S3, reusable modules deploying dev and prod networks plus an account-wide security baseline, keyless CI identity (GitHub OIDC), GitHub Actions pipelines with security gates and a prod approval, drift detection with deliberate failure drills and a rebuild from code, and a wrap-up that narrowed the CI plan role to least privilege, proved audit-log integrity and removed the unmanaged default VPC.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** teams that build AWS resources by hand in the console, and deploy with a long-lived admin access key, end up with environments nobody can rebuild and a key that can leak.
- **What this lab builds:** a secured AWS account; a workstation that reaches AWS and GitHub without stored passwords or keys; Terraform-managed infrastructure with its state in a hardened, versioned, encrypted, locked S3 bucket; and a keyless GitHub Actions pipeline that plans every pull request, applies on merge (prod after approval) and checks daily for drift.
- **Results (lab measurements):**
  - Zero long-lived credentials for people: AWS access uses short-lived role credentials; GitHub uses a passphrase-protected SSH key.
  - State bucket created from code: plan reviewed (**7 to add, 0 to destroy**), applied from the saved plan, then **7 of 7 security controls confirmed by AWS's own API responses**.
  - State locking proven: a second Terraform run was **refused** while the first held the lock.
  - One network module deployed **two environments** (dev, prod); the only differences between them are **4 reviewed input lines**.
  - Account baseline in code: CloudTrail with log file validation, EBS encryption by default, account-wide S3 Block Public Access, and the console-built budget **imported** without changing its settings (**1 imported, 10 added, 1 changed (tags only), 0 destroyed**).
  - All three environments (account, dev, prod) plan as **no changes** against AWS.
  - **Keyless CI:** GitHub Actions assumes AWS roles through OIDC with **no stored AWS keys**. A pull-request workflow obtained temporary credentials as `olaolu-gha-plan`; every disallowed combination (wrong role, branch push) was **denied**.
  - Least privilege proven with **11 of 11 IAM policy-simulator tests**: the apply role can manage only VPC networking in us-east-2 and only the dev/prod state files.
  - **Pipelines:** every pull request runs 6 required checks (format/validate, plan dev, plan prod, Checkov, gitleaks, and since 8F the OIDC trust test with the plan-role permission test) and gets a redacted plan comment per environment; nothing reaches `main` without a pull request.
  - **Real change delivered through the pipeline:** a tag change planned as **0 to add, 9 to change, 0 to destroy** per environment; dev applied automatically, prod waited for approval. AWS showed prod at **0 of 9** tagged before approval and **9 of 9** after.
  - **Gates proven by breaking them:** a formatting error and a deliberate SSH-open-to-the-internet security group were both **blocked from merging**; the insecure change never reached AWS.
  - **Drift detection:** a daily read-only plan of dev and prod opens a GitHub issue when AWS no longer matches the code, and closes it once they match again. A console change on dev was **detected, repaired through the pipeline, and the issue closed automatically**. The drill also exposed a blind spot (rules added to the default security group were invisible), which was fixed in the module.
  - **Failure drills, each diagnosed and recovered:** a held state lock (drift job failed safely, **no false alarm**), a committed fake secret (**merge blocked**), and a merged change needing a permission the deploy role doesn't have (**apply denied, prod never started, nothing created**, rolled back with a revert pull request).
  - **Rebuilt from code:** the dev network was destroyed (**13 destroyed**) and rebuilt (**13 added**) from Terraform alone; the re-plan and the pipeline's drift check both showed **no changes**.
  - **CI plan role narrowed from evidence:** CloudTrail showed the role used **8 EC2 read actions** out of the hundreds that `ReadOnlyAccess` grants. It now has only those (us-east-2), plus read access to the dev/prod state and their locks: **14/14** simulator allows and **16/16** denies as intended, drift run and pull-request plans green, and a test on every pull request that **fails if the permissions widen again**.

## 2. Why this lab: the problem and the evidence

**Job-market evidence.** In my analysis of 2,385 US cloud job postings (HiringCafe, November 2026), **infrastructure as code** appeared in 42% of postings, **Terraform** in 38%, and **identity** skills (IAM, SAML/OIDC, SSO, RBAC) in 20%. See the [portfolio README](../../README.md#how-these-labs-were-chosen) for the method.

**The production problem these skills solve.** When infrastructure is built by clicking through the console, environments drift apart (staging no longer matches production), changes go unreviewed, and nobody can say what a rebuild would take. Pipelines often authenticate with a permanent admin access key stored as a repository secret; if it leaks, an attacker has lasting access. And when Terraform state lives on one laptop, it can be lost, corrupted by two people at once, or leak the sensitive values it contains.

Requirements:
1. Strong, phishing-resistant sign-in for every human identity.
2. No long-lived credentials, for people or automation.
3. Infrastructure defined in code, reviewed and repeatable.
4. Terraform state stored centrally: private, encrypted, versioned and locked.
5. A cost alert in place before any resources exist.

## 3. Architecture

```mermaid
flowchart LR
    P["Engineer<br/>Google identity:<br/>2-Step Verification + passkey"]

    subgraph PC["Windows PC"]
        U["WSL 2 / Ubuntu 24.04<br/>AWS CLI · Terraform · Git"]
    end

    subgraph AWS["AWS project: olaolu-aws-project (us-east-2)"]
        STS["Sign-in via Google<br/>short-lived role credentials"]
        S3["S3 state bucket<br/>versioned · encrypted · TLS-only<br/>public access blocked · locking"]
        BUD["Budget alert<br/>$10 / month"]
    end

    GH["GitHub repo<br/>olaolu-aws-project (public since Phase 6)<br/>sign-in via Google + 2FA"]

    P --> U
    U -- "aws login" --> STS
    U -- "Terraform state<br/>read / write / lock" --> S3
    U -- "git push over SSH<br/>Ed25519 key + passphrase" --> GH
```

**Phase 4: modules, environments and the account baseline.** Each environment is a separate Terraform configuration with its own state file, so a mistake in dev can't touch prod or the account baseline.

```mermaid
flowchart TB
    subgraph CODE["Repository"]
        NM["modules/network"]
        AB["modules/account-baseline"]
    end

    subgraph STATE["S3 state bucket (one state file per environment)"]
        SD["dev/terraform.tfstate"]
        SP["prod/terraform.tfstate"]
        SA["account/terraform.tfstate"]
    end

    subgraph AWS["AWS account (us-east-2)"]
        subgraph DEV["dev VPC 10.10.0.0/16"]
            D1["2 public + 2 private subnets<br/>2 Availability Zones"]
        end
        subgraph PROD["prod VPC 10.20.0.0/16"]
            P1["2 public + 2 private subnets<br/>2 Availability Zones"]
        end
        subgraph BASE["Account baseline"]
            CT["CloudTrail<br/>log file validation"]
            LB["Trail log bucket<br/>encrypted · TLS-only · 365-day retention"]
            EBS["EBS encryption by default"]
            BPA["S3 Block Public Access<br/>account-wide"]
            BUD["Budget $10/month<br/>imported from console"]
        end
    end

    NM -- "envs/dev" --> DEV
    NM -- "envs/prod" --> PROD
    AB -- "envs/account" --> BASE
    CT --> LB
    DEV -.-> SD
    PROD -.-> SP
    BASE -.-> SA
```

**Phase 5: keyless CI identity.** GitHub issues each workflow run a short-lived signed token (OIDC). AWS STS checks the token's signature and its `sub` and `aud` claims against a role's trust policy and, only on an exact match, returns credentials that expire within an hour.

```mermaid
flowchart LR
    subgraph GH["GitHub: Olaolu-Ohiomoba/olaolu-aws-project"]
        PR["Workflow run on a pull request<br/>sub = …:pull_request"]
        ENV["Workflow job in environment dev / prod<br/>sub = …:environment:prod"]
        OTHER["Any other run<br/>(branch push, other repo)"]
    end

    TOK["GitHub OIDC token<br/>signed · ~minutes · aud = sts.amazonaws.com"]

    subgraph AWS["AWS account (us-east-2)"]
        IDP["IAM OIDC provider<br/>token.actions.githubusercontent.com"]
        STS["AWS STS<br/>AssumeRoleWithWebIdentity"]
        PLAN["olaolu-gha-plan<br/>8 EC2 reads us-east-2<br/>dev/prod state read + locks"]
        APPLY["olaolu-gha-apply<br/>VPC networking us-east-2<br/>dev/prod state only"]
        DENY["Denied"]
    end

    PR --> TOK
    ENV --> TOK
    OTHER --> TOK
    TOK --> STS
    IDP -. "verifies signature" .-> STS
    STS -- "sub = pull_request" --> PLAN
    STS -- "sub = environment:dev/prod" --> APPLY
    STS -- "no exact match" --> DENY
```

The identity roots (`bootstrap`, `envs/account`, `ci-identity`) are applied only from the laptop; the pipeline can never change its own permissions.

**Phase 6: pipelines.** A change reaches AWS only through a pull request that passes the required checks (five from Phase 6; the OIDC trust test became the sixth in 8F), then a merge to `main`. Dev applies automatically; prod waits for a human approval and runs only if dev succeeded.

```mermaid
flowchart LR
    BR["Feature branch"] --> PR["Pull request into main"]

    subgraph CHECKS["Terraform PR workflow: 5 required checks"]
        FV["fmt-validate<br/>no AWS access"]
        CK["checkov<br/>Terraform + workflow scan"]
        GL["gitleaks<br/>full-history secret scan"]
        PD["plan (dev)<br/>olaolu-gha-plan (read-only)"]
        PP["plan (prod)<br/>olaolu-gha-plan (read-only)"]
    end

    PR --> FV
    PR --> CK
    PR --> GL
    FV --> PD
    FV --> PP
    PD -. "redacted plan comment" .-> PR
    PP -. "redacted plan comment" .-> PR
    PR --> TT["trust-test (OIDC trust test workflow)<br/>plan-role permission test<br/>required since 8F"]

    RS{"Ruleset protect-main<br/>all 6 checks green?<br/>no bypass"}
    CHECKS --> RS
    TT --> RS
    RS -- "no" --> BLK["Merge blocked"]
    RS -- "yes: merge commit" --> MAIN["main"]

    subgraph APPLY["Terraform apply workflow"]
        AD["apply (dev)<br/>environment dev<br/>automatic"]
        APR["Required reviewer<br/>approves prod"]
        AP["apply (prod)<br/>environment prod"]
    end

    MAIN --> AD
    AD -- "only if dev succeeded" --> APR --> AP
    AD -- "olaolu-gha-apply" --> AWSD["dev VPC"]
    AP -- "olaolu-gha-apply" --> AWSP["prod VPC"]
```

**Phase 7: drift detection.** Once a day (and on demand), a read-only plan compares each environment with the code. Drift becomes a GitHub issue; an error (such as a held state lock) fails the job without raising a false drift alarm.

```mermaid
flowchart LR
    T["Schedule 06:17 UTC daily<br/>or Run workflow (manual)"] --> J["Terraform drift workflow<br/>GitHub environment drift (main only)"]
    J -- "OIDC: olaolu-gha-plan (read-only)" --> PL["terraform plan -detailed-exitcode<br/>dev and prod, separately"]
    PL -- "exit 0: no changes" --> OK["Job green<br/>open drift issue closed with a comment"]
    PL -- "exit 2: drift" --> ISS["Job red<br/>issue 'Drift detected: env' opened or updated<br/>(redacted plan inside)"]
    PL -- "exit 1: error, e.g. state lock" --> ERR["Job red, no issue<br/>an error is not drift"]
    ISS --> FIX["Fix by pull request<br/>pipeline applies, next drift run closes the issue"]
```

**Repository layout:**
```
.github/workflows/
├── oidc-trust-test.yml             # proves the role trust from GitHub's side (Phase 5)
├── terraform-pr.yml                # pull requests: fmt/validate, plan dev+prod, checkov, gitleaks
├── terraform-apply.yml             # merge to main: apply dev, then prod after approval
└── terraform-drift.yml             # daily + manual: read-only plan, drift becomes a GitHub issue (Phase 7)
modules/                            # reusable; later labs use them too
├── network/                        # VPC, subnets, route tables, locked default SG
├── account-baseline/               # CloudTrail + log bucket, EBS default encryption, S3 BPA
└── github-oidc/                    # GitHub OIDC provider + roles with exact-match trust
labs/01-foundation/
├── README.md
├── bootstrap/                      # creates the state bucket, then stores its own state in it
│   ├── versions.tf                 # Terraform >= 1.10, AWS provider ~> 6.0
│   ├── providers.tf                # region us-east-2 + default tags on every resource
│   ├── variables.tf · main.tf · outputs.tf
│   ├── backend.tf                  # S3 backend with native locking
│   └── .terraform.lock.hcl         # pinned provider version + checksums
├── envs/
│   ├── account/                    # account baseline + budget (state: account/)
│   │   ├── main.tf · budget.tf · variables.tf · outputs.tf
│   │   ├── account.example.tfvars  # placeholder; the real terraform.tfvars is git-ignored
│   │   └── backend.tf · providers.tf · versions.tf · .terraform.lock.hcl
│   ├── dev/                        # network, 10.10.0.0/16 (state: dev/)
│   └── prod/                       # network, 10.20.0.0/16 (state: prod/)
├── ci-identity/                    # OIDC provider + CI roles; laptop-only (state: ci-identity/)
└── evidence/
```

## 4. Design decisions

| Decision | Why | Trade-off |
| --- | --- | --- |
| AWS account created through AWS's new project-based sign-up (Free plan) | Uses the promotional credit; the Free plan cannot incur charges | No root user and a fixed Region (us-east-2); some services (Identity Center, GuardDuty, Security Hub) need advanced features, so Labs 5 and 7 may use a separate standard account |
| Google as the identity provider, with 2-Step Verification and a passkey | One strongly protected identity; passkeys resist phishing | Concentration of risk: Google unlocks AWS and GitHub, so backup passkeys and recovery codes are kept |
| `aws login` instead of access keys | Credentials expire after 15 minutes and refresh for at most 12 hours | Re-authentication in the browser each day |
| WSL 2 (Ubuntu) workstation | Matches the Linux and Bash environments most cloud teams use | Browser hand-off from WSL needs a manual copy of the sign-in link |
| Terraform installed from HashiCorp's signed apt repository | Packages are verified against HashiCorp's signing key (supply-chain protection) | One extra setup step |
| GitHub over SSH (Ed25519 key with passphrase) | No passwords or tokens stored on disk; the server's identity is verified | Passphrase entry on each push |
| Repository private until Lab 1 is reviewed | A public repository exposes its whole history | Made public in Phase 6A after a clean full-history scan of every commit and image ([p6-01](evidence/p6-01-history-secret-scan.txt)) |
| State in S3 with `use_lockfile = true` (Terraform 1.10+) | S3 itself enforces the lock with a conditional write; no DynamoDB table to build or pay for | Requires Terraform 1.10 or later everywhere, including CI |
| SSE-S3 (AES-256) instead of a KMS key | Encrypted at rest at no extra cost | No customer-managed key policy or key-level audit trail; revisit if state ever needs separate key control |
| Bucket name with a random suffix (`-afbd78`) | Globally unique without exposing the AWS account ID in code | Name is less self-describing |
| `prevent_destroy` on the bucket | A `terraform destroy` can't delete the project's state | Deliberate extra step to remove it at the very end |
| Noncurrent versions expire after 90 days | Recovery window for bad state, without unbounded storage | Versions older than 90 days can't be restored |
| Saved plans: `plan -out=tfplan`, then `apply tfplan` | What gets applied is exactly what was reviewed; a stale plan is refused | One more command per change |
| Modules at the repository root; one configuration per environment, each with its own state file | Dev and prod are built from the same reviewed code; a mistake in one environment can't change another | Some duplicated wiring files per environment |
| Separate `envs/account` configuration for account-wide settings | Settings that exist once per account (CloudTrail, EBS default, S3 BPA, budget) aren't duplicated per environment | One more configuration to plan and apply |
| No NAT gateway | A NAT gateway costs about $30+/month even when idle; nothing in the private subnets needs outbound internet yet | Private subnets have no internet route until a later lab adds NAT or VPC endpoints |
| No VPC flow logs yet | Avoids log storage cost before there is traffic to analyse | Network traffic isn't recorded; flow logs come with the observability lab (Lab 4) |
| Default security group stripped of all rules | Anything accidentally placed in the default group gets no traffic | Every workload needs its own explicit security group |
| `map_public_ip_on_launch = false`, including public subnets | Public IPs are a deliberate choice per resource, never automatic | One extra setting when a public IP is really needed |
| Non-overlapping CIDRs (dev 10.10.0.0/16, prod 10.20.0.0/16) | Keeps VPC peering or a VPN between environments possible later | Address plan must be tracked |
| Single-Region CloudTrail trail | This account type is fixed to us-east-2, so a multi-Region trail isn't available; all activity is in this Region anyway | Deviates from the CIS recommendation of a multi-Region trail; revisit on a standard account |
| Trail bucket policy scoped with `aws:SourceArn` | Only this trail can write to the bucket (prevents the "confused deputy" problem) | The trail ARN is computed in code so the policy exists before the trail |
| Imported the console budget with an `import` block instead of re-creating it | Keeps the budget's history and its verified alert email; shows how to bring hand-built resources under code | The code had to match the live settings exactly before applying (see troubleshooting) |
| Alert email in a git-ignored `terraform.tfvars`, with a committed `account.example.tfvars` | The personal email never enters the repository | Each workstation needs its own tfvars file |
| GitHub OIDC instead of AWS access keys stored as GitHub secrets | Nothing long-lived to leak; credentials last at most an hour and are tied to one repo and event | Trust conditions must exactly match GitHub's token format |
| CI roles in a separate, laptop-only root (`ci-identity`) | A pull request can never widen the pipeline's own permissions | Role changes need a local apply |
| `StringEquals` on `sub` and `aud`; wildcards rejected by module validation | Wildcard subjects are the classic OIDC misconfiguration that lets other repos or branches assume a role | Every allowed subject must be listed |
| Immutable subject format (`owner@ID/repo@ID`) | IDs are never reused, so a deleted or renamed repo's name can't be claimed to assume the roles | Two numeric IDs to look up; they are public |
| Plan role (Phases 5–7): `ReadOnlyAccess` plus write only to `*.tflock` objects | `terraform plan` can read everything it manages and take the state lock, but can change nothing | Pull-request plans could read the whole account (accepted risk until Phase 8A) |
| Plan role (Phase 8A): **only the 8 EC2 Describe actions CloudTrail showed it using** (us-east-2), list the state bucket, read dev/prod state, get/put/delete only the dev/prod locks | Least privilege built from observed calls, not guesses; can't read IAM, CloudTrail, other Regions, EC2 instance data or the account / ci-identity state | A module that reads more (e.g. Lab 2 instances) fails the PR plan with `UnauthorizedOperation`, and the action is added on purpose |
| Permission regression test in the trust-test workflow on every pull request, a **required** check since 8F | A re-attached `ReadOnlyAccess` would keep every plan green; this test turns it red and blocks the merge | 9 live AWS calls per pull request; any non-denial error counts as a failure, not a pass |
| Apply role: custom least-privilege policy instead of `PowerUserAccess` | Can manage only VPC networking in us-east-2 and only the dev/prod state files; can't touch IAM, CloudTrail, other state, or launch compute | A missing permission will show up as `AccessDenied` in the pipeline and must be added deliberately |
| Apply role trusts GitHub environments `dev` and `prod` | Environments can require approval and restrict deployment to `main` | Needed a public repository on GitHub Free (decided below) |
| Account ID kept in a GitHub secret, not in workflow files | GitHub masks secret values in logs | One setting to maintain |
| Repository made **public** in Phase 6A, after a full-history scan | On GitHub Free, environments, required reviewers and rulesets work only on public repositories | Everything ever committed is published: gitleaks runs before every push and as a required check |
| Ruleset `protect-main`: pull request required, 0 approvals, merge commits only, no force pushes or deletions, **empty bypass list** | Even the owner can't push straight to `main` or skip a failing check | A sole maintainer can't approve their own pull request, so the human gate sits on the prod environment instead |
| Five required status checks, including the `fmt-validate` gate job | A merge needs every check green; requiring the gate job keeps the merge blocked even when the plan jobs are skipped | Every required check must run on every pull request (no path filters on the PR workflow) |
| Redact 12-digit numbers in the job before posting the plan comment | GitHub masks secrets in logs, but not in text a workflow posts through the API | The `sed` step must stay in front of every output |
| Apply job: `plan -out=tfplan`, then `apply tfplan`, skipped when the plan shows no changes | Applies exactly the plan that ran in that job; no empty applies | The approver sees the pull request's plan, not the apply job's own plan (the job starts only after approval) |
| Prod `needs` dev; prod environment has a required reviewer and admin bypass off | A change is proven in dev before prod, and prod changes need a person's decision | Prod runs wait until someone approves |
| Apply runs queue and are never cancelled midway (`cancel-in-progress: false`) | A cancelled apply can leave AWS and state half-updated | A second merge waits for the first apply |
| Third-party actions pinned to full commit SHAs | A moved or hijacked tag can't change the code that runs with AWS credentials | Updates are manual (look up the new SHA) |
| Checkov and gitleaks installed directly (pinned version; gitleaks SHA-256 checked), not through marketplace actions | Fewer third-party actions in the credential path | A few more lines of workflow |
| Checkov findings either fixed or skipped **inline, per resource, with a written reason and review lab** | The scanner stays strict for new code; every exception is visible in review | 13 accepted findings to revisit in later labs |
| Daily drift check (plus manual runs) with the read-only plan role, through its own GitHub environment `drift` (main only, no reviewer) | Console changes are found within a day, by an identity that can't change anything | The plan role now also trusts `environment:drift`; still read-only |
| Drift raises **one GitHub issue per environment**: opened, updated on each red run, closed automatically when clean | A visible, trackable record instead of a red badge nobody reads | No paging or chat alert yet (observability is Lab 4) |
| Exit code 1 (error) fails the drift job but **never opens a drift issue** | A held lock or an expired credential is not drift; false alarms teach people to ignore alerts | Errors are seen only as a red run |
| Apply role can **revoke** security-group rules but not **authorize** them | The module manages only the default security group, with no rules; the pipeline may remove drift but can never open a port | A future lab that needs rules adds them back, scoped by condition |
| Default security group declares `ingress = []` and `egress = []` | Unset, these optional + computed attributes adopt whatever exists, so added rules were invisible to drift detection | None found |
| Failed applies are recovered with a **revert pull request**, not by widening the deploy role | A red pipeline is not a reason to grant permissions; the revert goes through the same checks | Takes a pull request instead of a quick fix |
| Destroy and rebuild drills run from the laptop with saved plans, not from the pipeline | The pipeline applies only on code changes and has no destroy path by design | The drill depends on a person running it |

## 5. Prerequisites

Windows 10/11 with WSL 2, an AWS account, a Google account with 2-Step Verification, a GitHub account with 2FA, Terraform 1.10+, AWS CLI v2.

## 6. Implementation

### Phase 1: secure the account

1. Created the AWS account (Free plan) with Google sign-in.
2. Enforced MFA through Google 2-Step Verification with a passkey.
3. Created a $10/month cost budget with email alerts, and verified the alert email address.
4. Confirmed the project's Region (us-east-2) and that no other team members exist.

**Google 2-Step Verification on, with a passkey registered.**
![Google 2-Step Verification enabled](evidence/p1-01-mfa-enabled.png)

**Monthly cost budget of $10 created before any infrastructure.**
![AWS budget](evidence/p1-02-budget.png)

**Starting point: Free plan, $0 spent.**
![Billing baseline](evidence/p1-03-billing-baseline.png)

### Phase 2: workstation setup

| Step | What was done | Evidence |
| --- | --- | --- |
| 2.1 | WSL 2 with Ubuntu confirmed | [p2-01-wsl-version.txt](evidence/p2-01-wsl-version.txt) |
| 2.2 | Ubuntu patched; Git, curl, unzip installed; Git identity set | [p2-02-base-tools.txt](evidence/p2-02-base-tools.txt) |
| 2.3 | AWS CLI v2 installed; signed in with `aws login` (no access keys; no IAM users exist) | [p2-03-aws-cli-identity.txt](evidence/p2-03-aws-cli-identity.txt) |
| 2.4 | Terraform installed from HashiCorp's signed repository | [p2-04-terraform-version.txt](evidence/p2-04-terraform-version.txt) |
| 2.5 | GitHub: 2FA, private email, SSH key, host fingerprint verified | [p2-05-github-ssh.txt](evidence/p2-05-github-ssh.txt), [p2-05-github-ssh-key.png](evidence/p2-05-github-ssh-key.png) |
| 2.6 | Private repository created; first commit pushed after a secret scan | [p2-06-github-repo.png](evidence/p2-06-github-repo.png), [p2-07-lab1-architecture.png](evidence/p2-07-lab1-architecture.png) (Lab 1 README diagram rendering on GitHub) |

### Phase 3: Terraform remote state

**The bootstrap problem.** Terraform needs somewhere to store state before it can create the bucket that will store state. Solution: create the bucket with local state, then migrate the state into the bucket, so the bucket holds its own record.

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 3.1 | `terraform init`, `terraform validate` | AWS provider v6.74.0 (signed by HashiCorp); configuration valid | [p3-01](evidence/p3-01-init-validate.txt) |
| 3.2 | `terraform plan -out=tfplan`, reviewed | **7 to add, 0 to change, 0 to destroy** | [p3-02](evidence/p3-02-plan.txt) |
| 3.3 | `terraform apply tfplan` | 7 added; bucket `olaolu-aws-project-tfstate-afbd78` | [p3-03](evidence/p3-03-apply.txt) |
| 3.4 | Added `backend.tf`; `terraform init -migrate-state` | State copied to `s3://…/bootstrap/terraform.tfstate` | [p3-04](evidence/p3-04-backend-init.txt) |
| 3.5 | Verified the migration, then removed local copies | Object in S3; 8 items tracked; plan = **no changes**; no state left on the laptop | [p3-05](evidence/p3-05-remote-state-verify.txt), [p3-05b](evidence/p3-05b-local-state-removed.txt) |
| 3.6 | Asked AWS for each security setting | 7 of 7 controls confirmed (table below) | [p3-06](evidence/p3-06-security-controls.txt) |
| 3.7 | Lock test with two terminals | Second run **refused** while the first held the lock | [p3-07](evidence/p3-07-state-lock-test.txt) |

### Phase 4: modules and environments

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 4A | Designed the layout: modules at the repository root, one configuration and state file per environment | Layout agreed before writing code | n/a |
| 4B | Wrote `modules/network` (inputs validated: CIDR format, 2–3 Availability Zones) | `terraform validate` passes | n/a |
| 4C | `envs/dev` from the module: plan, review, apply, verify | **13 to add, 0 to destroy**; all network checks pass; plan afterwards = no changes | [p4-01](evidence/p4-01-dev-plan.txt), [p4-02](evidence/p4-02-dev-apply.txt), [p4-03](evidence/p4-03-dev-verify.txt) |
| 4D | `envs/prod` copied from dev; only 4 values changed | `diff` shows **exactly the 4 intended lines**; 13 added | [p4-04](evidence/p4-04-dev-vs-prod-diff.txt), [p4-05](evidence/p4-05-prod-plan.txt), [p4-06](evidence/p4-06-prod-apply.txt) |
| 4E-1 | Read-only discovery of account settings before writing code | No trail; EBS default encryption off; no account-level S3 BPA; one console budget | [p4-07](evidence/p4-07-account-baseline-discovery.txt) |
| 4E-2 | `modules/account-baseline` and `envs/account`, with an `import` block for the budget | Final plan: **1 to import, 10 to add, 1 to change (tags only), 0 to destroy** | [p4-08](evidence/p4-08-account-plan.txt) |
| 4E-3 | Applied the saved plan, removed the `import` block, verified with the AWS CLI | **1 imported, 10 added, 1 changed, 0 destroyed**; 8 of 8 checks pass | [p4-09](evidence/p4-09-account-apply.txt), [p4-10](evidence/p4-10-account-verify.txt) |
| 4F | Planned all three environments with `-detailed-exitcode` | account, dev, prod: exit code **0** (no changes) | [p4-11](evidence/p4-11-all-envs-no-drift.txt) |

### Phase 5: keyless CI identity

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 5A | Read-only discovery: existing OIDC providers, GitHub roles, IAM summary | None existed; IAM reads allowed; 11 roles, quota 1000 | [p5-01](evidence/p5-01-oidc-discovery.txt) |
| 5B | `modules/github-oidc`: provider + roles from a map; exact-match trust; wildcards rejected | `terraform validate` passes | n/a |
| 5C | `ci-identity` root with the provider and the read-only plan role | **4 to add, 0 to destroy**; 4 added; IAM read-back matches; plan = no changes. Confirmed this account type allows OIDC providers | [p5-02](evidence/p5-02-ci-identity-plan.txt), [p5-03](evidence/p5-03-ci-identity-apply.txt), [p5-04](evidence/p5-04-ci-identity-verify.txt) |
| 5D | Least-privilege apply role; 11 IAM policy-simulator tests | **2 to add**, plan role unchanged; **11/11** allowed/denied as intended | [p5-05](evidence/p5-05-apply-role-plan.txt), [p5-06](evidence/p5-06-apply-role-apply.txt), [p5-07](evidence/p5-07-role-permission-tests.txt), [p5-07b](evidence/p5-07b-region-deny-source.txt) |
| 5E | GitHub workflow `oidc-trust-test.yml` on a pull request and a branch push | First PR run failed (plan role denied) → found GitHub's immutable `sub` format → fixed trust (**0 add, 2 change, 0 destroy**) → both runs green | [p5-08](evidence/p5-08-trust-fix-plan.txt), [p5-09](evidence/p5-09-trust-fix-apply.txt), [p5-10](evidence/p5-10-trust-test-push.png), [p5-11](evidence/p5-11-trust-test-pr.png) |
| 5F | README, module README, evidence; pull request #1 merged | All checks green before merge | this section |

### Phase 6: CI/CD pipelines

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 6A-1 | Full-history scan before going public: gitleaks (checksum-verified), a grep of every patch for account IDs and personal emails (pattern tested against fake values first), commit-author emails, and a visual check of every image ever committed | **Clean**: no secrets, 0 hits, noreply authors only, 9 of 9 images pass | [p6-01](evidence/p6-01-history-secret-scan.txt) |
| 6A-2 | Checked Actions settings while private; reworded the plan-role accepted risk; made the repository public; set fork pull-request workflows to "Require approval for all external contributors" | Public; fork workflows need approval; `GITHUB_TOKEN` read-only by default | [p6-02](evidence/p6-02-actions-settings-before-public.png), [p6-03](evidence/p6-03-fork-pr-approval-public.png) |
| 6B-1 | Environments `dev` (deploy from `main` only) and `prod` (`main` only + required reviewer); admin bypass off on both | Confirmed through the GitHub API, not just the settings page | [p6-04](evidence/p6-04-environment-dev.png), [p6-05](evidence/p6-05-environment-prod.png), [p6-06](evidence/p6-06-environments-api.txt) |
| 6B-2 | Ruleset `protect-main` (active, no bypass): PR required, merge commits only, no force pushes or deletions | A direct push to `main` was **rejected** (`GH013`); `main` unchanged | [p6-07](evidence/p6-07-ruleset-main.png), [p6-07b](evidence/p6-07b-ruleset-main.png), [p6-08](evidence/p6-08-ruleset-api.txt), [p6-09](evidence/p6-09-direct-push-rejected.txt) |
| 6C | `terraform-pr.yml`: `fmt-validate` (no AWS), then `plan (dev)` / `plan (prod)` with the read-only role; one redacted plan comment per environment, updated on each push | PR #2: all checks green; both plans **no changes**; 0 account IDs in the comments | [p6-10](evidence/p6-10-pr-checks.png), [p6-11](evidence/p6-11-plan-comment.png), [p6-12](evidence/p6-12-pr-checks-api.txt) |
| 6C-D/E | Made the 3 checks required; then pushed a deliberate formatting error | `fmt-validate` **failed**, plans skipped, **merge blocked**; `terraform fmt` fixed it and all checks went green | [p6-13](evidence/p6-13-ruleset-required-checks.png), [p6-14](evidence/p6-14-required-checks-api.txt), [p6-15](evidence/p6-15-merge-blocked.png), [p6-16](evidence/p6-16-fmt-failure-log.png), [p6-17](evidence/p6-17-checks-green-after-fix.png) |
| 6D | `terraform-apply.yml` on merge to `main`: dev automatically, prod after approval and only if dev succeeded | First run (PR #3): dev and prod **no changes**, apply step skipped; prod waited for approval | [p6-18](evidence/p6-18-apply-waiting-approval.png), [p6-19](evidence/p6-19-apply-run-complete.png), [p6-20](evidence/p6-20-apply-run-api.txt) |
| 6D-D | Real change through the pipeline: a `Repository` default tag on dev and prod (PR #4) | Plan comment **0 to add, 9 to change, 0 to destroy** (tags only); dev applied **0/9/0**; AWS before approval: dev 9/9, prod **0/9**; after approval: prod **9/9** | [p6-21](evidence/p6-21-plan-comment-tag-change.png), [p6-21a](evidence/p6-21a-plan-comment-tag-change.png), [p6-22](evidence/p6-22-dev-apply-log.png), [p6-23](evidence/p6-23-apply-run-dev-prod-applied.png), [p6-24](evidence/p6-24-repository-tag-aws-before-prod.txt), [p6-25](evidence/p6-25-repository-tag-aws-after-prod.txt) |
| 6E-A/B | Checkov baseline and triage: 15 findings (10 rules). Fixed 2 (abort incomplete uploads on the trail bucket, applied from the laptop; Availability Zones pinned by name); 13 skipped inline with a reason and review lab | Checkov **0 failed**; dev, prod and bootstrap plans no changes; account apply **0/1/0** | [p6-26](evidence/p6-26-checkov-baseline-and-triage.txt), [p6-27](evidence/p6-27-account-apply-f1.txt) |
| 6E-C | Added `checkov` and `gitleaks` jobs (PR #5); made them required (5 checks in total); merged | Runs didn't start at first (GitHub incident); after close and reopen, **6 of 6 green**; apply run after merge: dev and prod no changes | [p6-27b](evidence/p6-27b-githubstatus-incident.png), [p6-28](evidence/p6-28-pr5-security-checks-green.png), [p6-29](evidence/p6-29-ruleset-required-checks-5.png), [p6-29b](evidence/p6-29b-required-checks-api.txt), [p6-31](evidence/p6-31-apply-run-6e-dev-prod.png), [p6-31a](evidence/p6-31a-dev-plan-no-changes.png), [p6-31b](evidence/p6-31b-apply-run-6e-api.txt) |
| 6E-D | Deliberately insecure PR #6: a security group allowing SSH (tcp/22) from `0.0.0.0/0` in dev | `checkov` **failed** (CKV_AWS_24, CKV2_AWS_5), **merge blocked**, while `plan (dev)` passed with 1 to add; PR closed unmerged; nothing reached AWS | [p6-32](evidence/p6-32-insecure-pr-merge-blocked.png), [p6-33](evidence/p6-33-checkov-ckv-aws-24-log.png), [p6-33b](evidence/p6-33b-insecure-pr-blocked-api.txt), [p6-34](evidence/p6-34-insecure-pr-closed-unmerged.png) |
| 6F | README, control matrix, evidence; merged through the pipeline | Docs-only merge started **no** apply run (paths filter) | [p6-35](evidence/p6-35-pr7-docs-merge-no-apply.txt) |

### Phase 7: drift detection and failure drills

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 7A | Closed the 6F gap: removed `ec2:AuthorizeSecurityGroupIngress` / `Egress` from `olaolu-gha-apply` (laptop apply in `ci-identity`) | **0 to add, 1 to change, 0 to destroy**; re-plan no changes; simulator: Authorize\* `implicitDeny`, Revoke\* and `CreateVpc` allowed | [p7-01](evidence/p7-01-apply-role-authorize-removed-plan.txt), [p7-02](evidence/p7-02-apply-role-authorize-removed-verify.txt) |
| 7B-1 | Plan role also trusts `environment:drift`; GitHub environment `drift` (main only, no reviewer, admin bypass off) | **0/1/0** (trust policy only); confirmed through the API | [p7-03](evidence/p7-03-plan-role-drift-trust-plan.txt), [p7-04](evidence/p7-04-environment-drift.png), [p7-05](evidence/p7-05-drift-trust-and-environment-verify.txt) |
| 7B-2/3 | `terraform-drift.yml` (PR #8): daily schedule + manual run; per-environment plan with `-detailed-exitcode` and `-lock-timeout=120s`; opens, updates and closes one issue per environment | First manual run: dev and prod **green**, no issue | [p7-06](evidence/p7-06-drift-run-no-drift.png), [p7-07](evidence/p7-07-first-drift-run-api.txt) |
| 7C-1/2 | Console drift on dev: a tag `DriftTest=console` on the VPC and a harmless rule (tcp/443 from 10.10.0.0/16) on the default security group | Drift run: dev **red**, issue #9 opened. The plan showed **the tag only**: the security-group rule was invisible (blind spot) | [p7-08](evidence/p7-08-dev-baseline-before-drift.txt), [p7-09](evidence/p7-09-dev-default-sg-console-rule.png), [p7-10](evidence/p7-10-dev-after-console-drift.txt), [p7-11](evidence/p7-11-drift-run-dev-red.png), [p7-12](evidence/p7-12-drift-issue-dev.png), [p7-13](evidence/p7-13-drift-detected-dev-api.txt) |
| 7C-3/4 | Fix in `modules/network`: `ingress = []`, `egress = []` (PR #10); merged | Local plans: dev **0/2/0**, prod no changes. Pipeline: dev applied **0/2/0** (rule revoked, tag removed) with the revoke-only role; prod approved, no changes | [p7-14](evidence/p7-14-module-fix-local-plans.txt), [p7-16](evidence/p7-16-dev-apply-revoke-log.png), [p7-17](evidence/p7-17-dev-repaired-before-prod-approval.txt) |
| 7C-5 | Drift run after the repair | Both **green**; issue #9 **closed automatically** with a comment | [p7-18](evidence/p7-18-drift-issue-closed.png), [p7-19](evidence/p7-19-drift-loop-closed-api.txt) |
| 7D-1 | Lock drill: a laptop apply paused at its prompt held the dev lock during a manual drift run | `drift (dev)` failed after the 120 s lock wait; **no drift issue** (error, not drift); prod green; lock released; re-run green | [p7-20](evidence/p7-20-drift-dev-lock-error.png), [p7-21](evidence/p7-21-lock-drill-api.txt) |
| 7D-3 | Secret drill: PR #11 committed a fake API key | Required `gitleaks` check **failed**, merge blocked; closed unmerged. The CI log said only "leaks found: 1", so `--verbose` was added (PR #12): rule, file, line and commit now show, secret still `REDACTED` | [p7-22](evidence/p7-22-gitleaks-pr-merge-blocked.png), [p7-23](evidence/p7-23-gitleaks-log-finding.png), [p7-23b](evidence/p7-23b-gitleaks-log-verbose.png), [p7-23c](evidence/p7-23c-gitleaks-pr-blocked-api.txt), [p7-24](evidence/p7-24-gitleaks-pr-closed-unmerged.png), [p7-25](evidence/p7-25-gitleaks-pr-closed-api.txt) |
| 7D-2 | AccessDenied drill: PR #13 added a DHCP options set (free, not attached) to dev; the apply role has no `ec2:CreateDhcpOptions`; merged on purpose | All PR checks green, plan **1 to add**. `apply (dev)` failed: **403 `UnauthorizedOperation`** (implicit deny); `apply (prod)` **skipped**; nothing created; CloudTrail logged the denied call. Revert PR #14: plans no changes; apply run green | [p7-26](evidence/p7-26-accessdenied-pr-plan-dev.png), [p7-27](evidence/p7-27-accessdenied-run-dev-failed-prod-skipped.png), [p7-28](evidence/p7-28-accessdenied-dev-apply-log.png), [p7-29](evidence/p7-29-accessdenied-diagnosis.txt), [p7-30](evidence/p7-30-revert-pr-plan-dev-no-changes.png), [p7-31](evidence/p7-31-revert-apply-run-green.png), [p7-32](evidence/p7-32-accessdenied-drill-api.txt) |
| 7E | Destroyed and rebuilt dev from code (laptop, saved plans, each approved) | **13 destroyed** (11 s), prod untouched; **13 added** (15 s) with new IDs; re-plan no changes; default security group 0 rules; pipeline drift run green | [p7-33](evidence/p7-33-dev-before-destroy.txt), [p7-34](evidence/p7-34-dev-vpc-before-destroy.png), [p7-35](evidence/p7-35-dev-after-destroy.txt), [p7-36](evidence/p7-36-dev-vpc-after-destroy.png), [p7-37](evidence/p7-37-dev-rebuilt-verified.txt), [p7-38](evidence/p7-38-drift-run-green-after-rebuild.png), [p7-38b](evidence/p7-38b-drift-run-after-rebuild-api.txt) |
| 7F | Apply summary fixed (reports the apply step's own outcome); README, control matrix, evidence | Apply run after the fix: dev and prod no changes, summary wording correct | [p7-40](evidence/p7-40-apply-run-after-summary-fix.png), [p7-40b](evidence/p7-40b-apply-run-after-summary-fix-api.txt) |

**Dev IDs changed in 7E.** The dev VPC is now `vpc-0eb215547e3062d71` (was `vpc-0a31f77e5e278fa19`); evidence from Phases 4–7D shows the old IDs. IDs are not part of the design; the code is.

### Phase 8: wrap-up

| Step | What was done | Result | Evidence |
| --- | --- | --- | --- |
| 8A-A | Discovery: every API call the CI roles made since 2026-12-01, from CloudTrail (`lookup-events`, grouped by role and action) | Plan role: **8 EC2 Describe actions** + `sts:GetCallerIdentity`; no IAM, CloudTrail, KMS or S3 management calls. (S3 object reads are data events, not in this trail; the S3 scope comes from the backend configuration) | [p8-01](evidence/p8-01-plan-role-discovery.txt) |
| 8A-B | Scoped inline policy replaces `ReadOnlyAccess`; checked before applying with Access Analyzer `validate-policy` and `simulate-custom-policy` | **0 findings**; **14/14** expected allows allowed, **16/16** expected denies `implicitDeny`; saved plan **0 to add, 1 to change, 1 to destroy** (the destroy only detaches the AWS-managed policy) | [p8-02](evidence/p8-02-plan-policy-validated.txt), [p8-03](evidence/p8-03-ci-identity-plan.txt) |
| 8A-C | Laptop apply in `ci-identity` | **0/1/1**; re-plan no changes; IAM: 0 managed policies, 1 inline policy with 4 statements | [p8-04](evidence/p8-04-plan-role-applied.txt) |
| 8A-D1 | Manual drift run (`environment:drift` path) | dev and prod **green** in 28 s, no issue; CloudTrail: the same 8 actions, **0 denials** | [p8-05](evidence/p8-05-drift-run-narrowed-role.png), [p8-05b](evidence/p8-05b-drift-run-narrowed-role-api.txt) |
| 8A-D2 | Pull request #16 (`pull_request` path) | **6/6 checks green**; both plan comments no changes | [p8-06](evidence/p8-06-pr-plans-narrowed-role.png) |
| 8A-D3 | Permission regression test added to `oidc-trust-test.yml`; checked locally with a fake `aws` (pass and mismatch paths), then live | Real plan-role session: **9/9** as expected (2 allowed, 7 denied incl. us-east-1, IAM, CloudTrail, account and ci-identity state). PR #16 merged; no apply run (paths filter) | [p8-07](evidence/p8-07-trust-test-permission-table.png), [p8-07b](evidence/p8-07b-trust-test-permission-api.txt) |
| 8B-1 | `aws cloudtrail validate-logs` over the trail's whole life (from 2026-12-01) | **68/68 digest files valid, 346/346 log files valid**: no log was altered, deleted or added afterwards | [p8-08](evidence/p8-08-cloudtrail-validate-logs.txt) |
| 8B-2 | Prod network checked in AWS, the same checks as dev in 4C | 10.20.0.0/16; 4 subnets, no automatic public IPs; private route table local only; default security group **0/0** rules; **0** NAT gateways, Elastic IPs, network interfaces, instances | [p8-09](evidence/p8-09-prod-network-verified.txt) |
| 8B-3 | Cost reframed as **Cost by design** (section 11); avoided-cost prices checked with the AWS Price List API; actual spend checked in Cost Explorer | Within the Free plan credit | section 11 |
| 8C-1 | Read-only discovery of the AWS default VPC (created by AWS, never in Terraform); permissions checked with `--dry-run` | Unused (0 network interfaces); 3 public subnets that **auto-assign public IPs**; route to the internet; default security group **not restricted** (fails the CIS default-security-group check); deletion allowed | [p8-11](evidence/p8-11-default-vpc-discovery.txt) |
| 8C-2 | Deleted it from the laptop CLI: detach and delete the internet gateway, 3 subnets, the VPC | `default-vpc` attribute **none**; only the dev and prod VPCs remain; dev and prod plans **no changes**; CloudTrail recorded the 6 calls | [p8-12](evidence/p8-12-default-vpc-deleted.txt) |
| 8C-3/4 | Kept the OIDC trust-test workflow (it now holds the permission test); removed stale local staging copies; redrew the guide's architecture figure | Decisions recorded | this section |
| 8D | End-of-lab inventory of everything left in AWS; removed two old git-ignored saved plan files from the laptop | 21 tagged resources, all in Terraform and kept on purpose; **0** instances, NAT gateways, Elastic IPs, volumes, snapshots, load balancers, endpoints, network interfaces, customer KMS keys, log groups; 2 VPCs | [p8-13](evidence/p8-13-end-of-lab-inventory.txt) |
| 8E | Final README, control matrix and guide | Lab 1 complete | this section |
| 8F | Review found the permission test could fail without blocking a merge (`trust-test` was not required). Made `trust-test` a required check; pinned its AWS credentials action to the same commit SHA as the other workflows (was a movable tag) | Ruleset requires **6** checks (API); this PR's 6 checks green, permission test 9/9 | [p8-14](evidence/p8-14-ruleset-trust-test-required.png), [p8-14b](evidence/p8-14b-ruleset-trust-test-required-api.txt) |

## 7. Testing and validation

**Security controls, as reported by the AWS API (`aws s3api get-*`):**

| # | Control | AWS response | Result |
| --- | --- | --- | --- |
| 1 | Versioning | `"Status": "Enabled"` | Pass |
| 2 | Encryption at rest | `"SSEAlgorithm": "AES256"` (SSE-C also blocked by AWS default) | Pass |
| 3 | Block Public Access | all four settings `true` | Pass |
| 4 | Object ownership | `"BucketOwnerEnforced"` (ACLs disabled) | Pass |
| 5 | Encryption in transit | Policy `Deny` when `aws:SecureTransport` is `false` | Pass |
| 6 | Lifecycle | noncurrent versions expire after 90 days; failed uploads after 7 | Pass |
| 7 | Tagging | Project, Environment, Owner, ManagedBy, Lab | Pass |

**State lock test.** Terminal 1 ran `terraform apply` and paused at the approval prompt, holding the lock. Terminal 2's `terraform plan` was refused:

```
Error: Error acquiring the state lock
... api error PreconditionFailed ...  (HTTP 412)
Lock Info:
  Path:      olaolu-aws-project-tfstate-afbd78/bootstrap/terraform.tfstate
  Operation: OperationTypeApply
  Who:       olaol@DESKTOP-DVIT3D5
```

The `412 PreconditionFailed` shows how native S3 locking works: Terraform writes the `.tflock` object only if it doesn't already exist (a conditional write), so S3 itself rejects a second writer. Answering "no" in Terminal 1 released the lock; the state object's timestamp was unchanged, and `terraform plan` returned no changes.

**Phase 4 network checks (dev shown; prod identical apart from CIDRs):**

| # | Check | Result |
| --- | --- | --- |
| 1 | Subnets spread across 2 Availability Zones (us-east-2a, 2b) | Pass |
| 2 | `MapPublicIpOnLaunch` false on all 4 subnets | Pass |
| 3 | Private route table has only the local route (no internet path) | Pass |
| 4 | Default security group: no inbound, no outbound rules | Pass |
| 5 | Plan after apply: no changes | Pass |

**Phase 4 account baseline, as reported by the AWS API:**

| # | Check | AWS response | Result |
| --- | --- | --- | --- |
| 1 | Trail configuration | `LogFileValidation: True`, `GlobalEvents: True`, `MultiRegion: False` (by design) | Pass |
| 2 | Trail status | `IsLogging: True`, `LatestDeliveryError: None` | Pass |
| 3 | Log delivery | Log files and signed digest files present in the trail bucket | Pass |
| 4 | EBS encryption by default | `"EbsEncryptionByDefault": true` | Pass |
| 5 | Account-level S3 Block Public Access | all four settings `true` | Pass |
| 6 | Budget filter survived the import | still excludes `RECORD_TYPE` Credit and Refund | Pass |
| 7 | Budget tags | the five project tags | Pass |
| 8 | Plan after removing the `import` block | No changes | Pass |

**Phase 5 role boundaries (IAM policy simulator, `aws iam simulate-principal-policy`):**

| # | Role and action | Expected | Actual |
| --- | --- | --- | --- |
| 1 | apply: `ec2:CreateVpc` in us-east-2 | allowed | allowed |
| 2 | apply: `ec2:CreateVpc` in us-west-2 | implicitDeny | **explicitDeny** (an Organizations SCP above the account; stronger than designed) |
| 3 | apply: `ec2:RunInstances` | implicitDeny | implicitDeny |
| 4 | apply: `iam:CreateRole` | implicitDeny | implicitDeny |
| 5 | apply: `cloudtrail:StopLogging` | implicitDeny | implicitDeny |
| 6 | apply: write `dev/terraform.tfstate` | allowed | allowed |
| 7 | apply: write `account/terraform.tfstate` | implicitDeny | implicitDeny |
| 8 | apply: write `ci-identity/terraform.tfstate` | implicitDeny | implicitDeny |
| 9 | plan: `ec2:CreateVpc` | implicitDeny | implicitDeny |
| 10 | plan: write `dev/terraform.tfstate` | implicitDeny | implicitDeny |
| 11 | plan: write `dev/terraform.tfstate.tflock` | allowed | allowed |

**Phase 5 trust, tested with real GitHub tokens:**

| Run | Token `sub` | Plan role | Apply role |
| --- | --- | --- | --- |
| push to `phase5-oidc` | `repo:Olaolu-Ohiomoba@363023321/olaolu-aws-project@1477762107:ref:refs/heads/phase5-oidc` | denied ✓ | denied ✓ |
| pull request #1 | `repo:Olaolu-Ohiomoba@363023321/olaolu-aws-project@1477762107:pull_request` | **allowed ✓** (`assumed-role/olaolu-gha-plan/GitHubActions`) | denied ✓ |

**Phase 6 pipeline gates, each tested by trying to get past it:**

| # | Attempt | Expected | Actual | Evidence |
| --- | --- | --- | --- | --- |
| 1 | Push a commit straight to `main` | rejected | **rejected** (`GH013: Changes must be made through a pull request`) | p6-09 |
| 2 | Pull request with a formatting error | merge blocked | `fmt-validate` failed; **merge blocked** | p6-15, p6-16 |
| 3 | Pull request adding SSH open to the internet | merge blocked | `checkov` failed (CKV_AWS_24); **merge blocked**; `plan (dev)` alone would have passed | p6-32, p6-33 |
| 4 | Merge to `main` with real changes | dev applies; prod waits | dev applied 0/9/0; prod waited, AWS showed prod **0/9** tagged | p6-22, p6-24 |
| 5 | Approve prod | prod applies | prod **9/9** tagged | p6-23, p6-25 |
| 6 | Merge with no infrastructure changes | apply step skipped | plan exit code 0; apply step **skipped** in dev and prod | p6-31a, p6-31b |
| 7 | Plan comment on a public pull request | no account ID | **0** 12-digit numbers in the comments | p6-12 |

**Phase 7 drills, each run against the live pipeline:**

| # | Drill | Expected | Actual | Evidence |
| --- | --- | --- | --- | --- |
| 1 | Console tag on the dev VPC | drift flagged | dev **red**, issue #9 opened | p7-11, p7-12 |
| 2 | Console rule on the dev default security group | drift flagged | **missed** (blind spot); after the module fix, the next apply revoked it | p7-13, p7-16 |
| 3 | Apply role adds a security-group rule | denied | `implicitDeny` (simulator) | p7-02 |
| 4 | State lock held during a drift run | job fails, no issue | failed after the lock wait; **no issue** | p7-20, p7-21 |
| 5 | Fake secret in a pull request | merge blocked | `gitleaks` failed; **merge blocked** | p7-22, p7-23b |
| 6 | Merged change needing a missing permission | dev apply fails; prod doesn't start | 403 `UnauthorizedOperation`; prod **skipped**; nothing created | p7-27, p7-28, p7-29 |
| 7 | Roll back the failed change | revert plans as no changes | **no changes**; apply run green | p7-30, p7-31 |
| 8 | Destroy and rebuild dev | identical configuration | re-plan **no changes**; drift run green | p7-37, p7-38 |

**Phase 8A plan-role least privilege (live GitHub session, every pull request; simulator results in p8-02):**

| # | Plan-role call | Expected | Actual |
| --- | --- | --- | --- |
| 1 | `ec2 describe-vpcs` in us-east-2 | allowed | allowed |
| 2 | `s3api head-object` on the dev state | allowed | allowed |
| 3 | `ec2 describe-vpcs` in us-east-1 | denied | denied |
| 4 | `ec2 describe-instances` (instance data, e.g. user data, is out of scope) | denied | denied |
| 5 | `iam get-role` | denied | denied |
| 6 | `cloudtrail describe-trails` | denied | denied |
| 7 | `s3api list-buckets` | denied | denied |
| 8 | `s3api head-object` on the account state | denied | denied |
| 9 | `s3api head-object` on the ci-identity state | denied | denied |
| 10 | Drift run and pull-request plans (dev, prod) with the new policy | green, no changes | **green**, no changes; CloudTrail **0 denials** |

## 8. Troubleshooting log

| Symptom | Cause | Fix |
| --- | --- | --- |
| `wsl --install -d ubuntu` → `Wsl/InstallDistro/ERROR_ALREADY_EXISTS` | Ubuntu was already installed | Checked the existing install (`wsl -l -v`: VERSION 2) instead of reinstalling |
| `aws login` → `gio: ... Operation not supported` | WSL can't open the Windows browser | Copied the sign-in link printed above the `gio:` line into the Windows browser |
| Budget email verification "Pending" | Recipients added after 2026-09-30 must verify before alerts send | Verified via "Resend verification"; a control that exists isn't necessarily working |
| `wsl -l -v` output saved with spaces between letters | Windows wrote UTF-16 text | Saved with `Out-File -Encoding utf8` and removed stray null characters |
| VS Code didn't show "WSL: Ubuntu" | WSL extension not installed; folder opened from the Windows side | Installed the WSL extension; reopened with `code .` from the Ubuntu terminal |
| Evidence file started with `]633;E;…` | VS Code terminal shell-integration codes captured into the file | Removed the codes; check each saved file |
| `terraform console` didn't create a `.tflock` | `console` doesn't hold the state lock in this setup | Held the lock with an `apply` paused at its approval prompt (temporary tag, answered "no", tag removed) |
| First budget import plan showed the budget's credits/refunds filter, `metrics` and `billing_view_arn` being **removed**, and all 3 alerts being re-created | After an import, Terraform changes the resource to match the code; the code didn't yet describe those console settings | Read every `~` line of the plan; added the missing arguments until the only change was adding tags. Without the filter, the $100 credit would have hidden real spend from the alerts |
| Plan still re-created the alerts after the code was fixed | The email in `terraform.tfvars` differed from AWS's copy only in capitalisation | Compared lengths and a case-insensitive match; rewrote the file from the value AWS returned |
| Two `account-baseline` folders in VS Code | Module files created inside `envs/account/modules/` by mistake | Deleted the duplicate; modules live only at the repository root |
| VS Code underlined module inputs as "unexpected attribute" after a successful apply | The Terraform extension cached the module before its variables existed | `Developer: Reload Window`; `terraform validate` was already passing |
| `Broken pipe` lines in the verification output | `head -n 5` stopped reading `aws s3 ls` early | Harmless; left in the evidence unedited |
| Secret scan flagged three lines in lock files | Provider checksums (`zh:`) contain 12-digit runs | False positive; the scan now skips `zh:`/`h1:` lines |
| Simulator returned `explicitDeny` for us-west-2 instead of the predicted `implicitDeny` | Our policies have no Deny; the simulator showed `AllowedByOrganizations: false` and no permissions boundary | An AWS Organizations SCP above the project account blocks other Regions. Recorded as a second guardrail |
| **Pull-request run: plan role denied** when it should be allowed | The repo uses GitHub's **immutable OIDC subject format** (default for repositories created after mid-2026): `repo:Olaolu-Ohiomoba@363023321/olaolu-aws-project@1477762107:…`. The trust policy expected the classic `repo:Olaolu-Ohiomoba/olaolu-aws-project:…` | Added a workflow step that decodes and prints only the token's `sub`; added `github_owner_id` / `github_repository_id` to the module; re-applied (2 trust policies changed in place); both runs green |
| The push test passed before the fix | It only expected denials, and a wrong policy also denies | Every access test needs a case that must succeed; the PR test caught the problem |
| Workflow started no jobs (`Invalid workflow file`, 0 checks) | A pasted step had wrong YAML indentation | Replaced the whole file; validated locally with `python3 -c 'import yaml…'` before pushing |
| `No file or directory at ../../../modules/github-oidc` | Command run from the repo root; relative paths depend on the current folder | `cd labs/01-foundation/ci-identity` first |
| `No valid credential sources found` | The `aws login` session reached its maximum lifetime | `aws login`, then `aws sts get-caller-identity` |
| `sudo` through Claude Code's `!` prefix: "a terminal is required to read the password" | No interactive terminal for the password prompt | Ran the `sudo` step in a normal Ubuntu terminal |
| gitleaks reported 8 commits scanned, history has 11 | gitleaks scans commits with text changes; the others were an empty commit, an image-only commit and a merge | Checked per-commit counts before trusting the number |
| The scan's own evidence file failed the secret scan | It described the search patterns and fake test values | Reworded the evidence file |
| Fork-approval setting not shown while the repository was private | The setting exists only for public repositories | Checked the private-repo settings first, made the repository public, then set approval straight away |
| Environment settings page showed admin bypass off, the API still said `true` | "Save protection rules" hadn't been clicked; the API's `updated_at` was older than the change | Saved, rechecked the API. Confirm settings through the API, not the page |
| Required `plan (dev)` / `plan (prod)` stuck at "Expected — waiting" after `fmt-validate` failed | A skipped matrix job reports one check with the literal name `plan (${{ matrix.env }})`, never the expanded names | Expected; the merge was still blocked because `fmt-validate` is required too. Always require the gate job |
| PR #2 merged without the apply workflow | The commit adding it hadn't been pushed before the merge | Opened PR #3 for it. Check the pull request's head commit before merging |
| Dev apply screenshot showed the plan line, not "Apply complete!" | Captured the wrong step | Retook it from the `terraform apply` step |
| No "Apply complete!" line on a merge with no changes | The apply step runs only when the plan exit code is 2 | Expected: verify the plan step ("No changes") instead |
| No workflow ran on PR #5 for hours (neither workflow, none awaiting approval) | A GitHub incident delayed event delivery (githubstatus.com) | Closed and reopened the PR to resend the event. If every workflow is missing, check githubstatus.com before debugging your own YAML |
| Checkov wouldn't install locally (`ensurepip` missing) | Ubuntu lacked `python3.12-venv` | Installed the package, then ran Checkov from a virtual environment |
| Screenshots saved as `name..png` | Windows added a second extension | Renamed before copying into the repository |
| Drift run green although a rule had been added to the default security group | `ingress` / `egress` are optional + computed; when unset, Terraform adopts what exists and never reports it | Declared `ingress = []` / `egress = []` in the module; the next apply revoked the rule |
| CI gitleaks log said only "leaks found: 1" | The job ran without `--verbose` | Added `--verbose` (kept `--redact`): rule, file, line and commit now show |
| Two runs listed for one pull-request push | Two workflows trigger on `pull_request` (Terraform PR and the OIDC trust test) | Expected; only the Terraform PR checks are required |
| IAM simulator said `explicitDeny` for an action the role should simply lack | No Region in the simulation; the Region-limiting SCP above the account denies it | Pass `aws:RequestedRegion=us-east-2` as context: the result became `implicitDeny` |
| Apply summary said "changes applied (job status: failure)" on a denied apply | It used `job.status`, not the apply step's result | Summary now reads `steps.apply.outcome`: "changes applied" only on success, otherwise "APPLY FAILED" |
| Tag search still listed the deleted default security group | The Resource Groups Tagging API index lags behind deletions | Confirmed with the EC2 API (`InvalidGroup.NotFound`); use the service's own API as the final check |
| `simulate-custom-policy` → `InvalidInput: Policy input list item 1 has invalid content` | `--policy-input-list file://policy.json` reads the file as a JSON *list*, not as one policy document | Passed the policy text itself: `--policy-input-list "$(cat policy.json)"` |
| A glob in a test loop turned `*` into a file name (`backend.tf`) | The shell expanded the unquoted `*` resource | `set -f` (or quote it) before passing `*` as an ARN |
| CloudTrail showed none of the 8C delete calls straight after they ran | CloudTrail delivers events a few minutes late | Re-checked about 15 minutes later: all 6 calls present |
| Scheduled drift run started at 07:41 UTC, not 06:17 | GitHub delays scheduled workflows when it is busy | Expected: the drift check is "about daily", not exact. A missed day would show as a gap in the run list |

## 9. Security considerations

- No long-lived credentials: no IAM users or access keys; GitHub uses an SSH key protected by a passphrase.
- **Accepted risk:** the CLI session uses `AccountFullAccessRole` (full access to the project account). Compensating controls: Google 2-Step Verification with a passkey, and credentials that expire. To be narrowed in Lab 5.
- State can contain sensitive values, so it lives only in the private, encrypted, TLS-only bucket. `*.tfstate`, `.terraform/` and saved plans are excluded by `.gitignore`.
- A stuck lock is cleared with `terraform force-unlock <ID>` only after confirming no run is in progress.
- Account IDs and personal email addresses are redacted from all evidence.
- Account activity is recorded by CloudTrail; the log bucket accepts writes only from this trail (`aws:SourceArn`), over TLS, and keeps logs for 365 days. Signed digest files make deleted or altered logs detectable; `validate-logs` in 8B found every digest and log file valid.
- **Accepted risk:** the trail covers us-east-2 only. This account can't use other Regions, so no activity is unrecorded today; a standard account would use a multi-Region trail.
- **Known gap:** no VPC flow logs yet (Lab 4).
- The budget alert email is supplied from a git-ignored `terraform.tfvars`; only a placeholder example is committed.
- **CI has no stored AWS keys.** GitHub Actions uses OIDC; roles trust only this repository (by immutable owner and repo IDs), only exact `sub` values, and only tokens issued for `sts.amazonaws.com`. Sessions last at most one hour.
- **Separation of duties:** the pipeline can't modify IAM, CloudTrail, the account baseline or its own roles; those roots are applied only from the laptop.
- **Closed in Phase 8A (was an accepted risk, owner: Olaolu Ohiomoba):** the plan role had `ReadOnlyAccess`, so a pull-request plan could read everything in the account, including state files. It now has only the 8 EC2 read actions CloudTrail showed it using (us-east-2), read access to the dev/prod state, and the dev/prod locks; a test on every pull request fails if it can read IAM, CloudTrail, other Regions, EC2 instances or the account / ci-identity state. It can still read the dev/prod network state, which a plan needs. The compensating controls below stay in place:
  - Only the repository owner can push branches, so only the owner's pull requests can assume the role.
  - Pull requests from forks get no OIDC token and no secrets, and their `GITHUB_TOKEN` is read-only (GitHub defaults, kept: "Run workflows from fork pull requests" off before going public; "Require approval for all external contributors" on after).
  - No workflow uses `pull_request_target`.
  - Role sessions last at most one hour, and every role assumption is recorded by CloudTrail.

  Evidence: [p6-02](evidence/p6-02-actions-settings-before-public.png), [p6-03](evidence/p6-03-fork-pr-approval-public.png); narrowing: [p8-01](evidence/p8-01-plan-role-discovery.txt) to [p8-07b](evidence/p8-07b-trust-test-permission-api.txt).
- The AWS account ID is a GitHub Actions secret, so it is masked (`***`) in workflow logs and never appears in workflow files. Plan text is also redacted (`sed`) before it is posted as a comment, because log masking doesn't cover comments.
- **Change control on `main`:** ruleset `protect-main` (no bypass, including for the owner) requires a pull request and 6 passing checks (the sixth, `trust-test`, added in 8F); force pushes and deletion are blocked. Prod deployments need a required reviewer's approval; environments accept deployments only from `main`.
- **Supply chain:** third-party actions are pinned to full commit SHAs; Terraform and Checkov versions are pinned; gitleaks is checksum-verified; `terraform init -lockfile=readonly` refuses provider changes that aren't in the committed lock file. Workflow tokens default to `contents: read`; only jobs that need it get `id-token: write` or `pull-requests: write`.
- **Security scanning:** Checkov scans Terraform and workflow files and gitleaks scans the full git history on every pull request; both are required checks. 13 Checkov findings are accepted inline, each with a reason and the lab that will review it (KMS encryption, multi-Region trail, cross-Region replication, access logging, flow logs, CloudWatch delivery, SNS, event notifications).
- **Closed in Phase 7A (found in 6F):** the apply role could add rules to existing security groups (`ec2:AuthorizeSecurityGroupIngress`). It now has only the `Revoke*` actions: the pipeline can remove a rule (proven in 7C, when it revoked a console-added rule) but can't open one. Rules come back, scoped by condition, only when a lab needs them.
- **Drift detection is a detective control:** a daily read-only plan of dev and prod. A console change is found within about a day and recorded as a GitHub issue; there is no real-time alerting yet (Lab 4). Only resources Terraform manages are compared; resources created outside Terraform are not seen.
- **Closed in Phase 8C (was a known gap):** the AWS default VPC, created by AWS outside Terraform, had public subnets that auto-assign public IPs and an unrestricted default security group. It was unused and has been deleted, so a resource launched without a chosen subnet now fails instead of landing in a public network. Only the Terraform-managed dev and prod VPCs remain.

## 10. Controls and compliance

This lab **implements controls aligned to** the frameworks below; it is not a compliance certification. NIST IDs checked against the official SP 800-53 Rev. 5.2.0 catalogue; the portfolio-wide mapping, including CIS items, is in the [control matrix](../../docs/compliance/control-matrix.md).

| Control | NIST SP 800-53 Rev. 5 | How it is enforced | Evidence |
| --- | --- | --- | --- |
| Multi-factor authentication for privileged access | IA-2(1) | Google 2-Step Verification with a passkey gates AWS and GitHub sign-in | p1-01 |
| No long-lived authenticators | IA-5 | `aws login` short-lived role credentials; no IAM users or access keys | p2-03 |
| Least privilege (accepted risk) | AC-6 | Full-access role documented as an accepted risk with compensating controls; to be narrowed in Lab 5 | p2-03 |
| Software integrity | SI-7 | Terraform and the AWS provider verified against HashiCorp signatures; provider checksums pinned in `.terraform.lock.hcl` | p2-04, p3-01 |
| Session authenticity (server identity verified) | SC-23 | GitHub's SSH host fingerprint checked against the published value | p2-05 |
| Baseline configuration | CM-2 | The state bucket and its settings are defined in Terraform and version-controlled | p3-02, p3-03 |
| Configuration change control | CM-3 | Changes previewed with `terraform plan`, applied only from the reviewed saved plan; state locking prevents concurrent changes | p3-02, p3-07 |
| Access enforcement | AC-3 | Block Public Access (all four), ACLs disabled (BucketOwnerEnforced) | p3-06 |
| Protection of information at rest | SC-28 | SSE-S3 (AES-256) default encryption | p3-06 |
| Transmission confidentiality | SC-8 | Bucket policy denies any request not using TLS | p3-06 |
| Backup of state | CP-9 | S3 versioning keeps prior state versions for 90 days | p3-06 |
| Cost guardrail | Not a NIST control (governance practice) | $10/month budget with verified email alerts; now managed in Terraform | p1-02, p4-10 |
| Audit events and record generation | AU-2, AU-12 | CloudTrail records management events, including global services | p4-10 |
| Protection and retention of audit information | AU-9, AU-11 | Trail bucket: private, TLS-only, versioned, writable only by this trail; 365-day retention | p4-08, p4-10 |
| Integrity of audit logs | SI-7 | CloudTrail log file validation (signed digest files); `validate-logs`: 68/68 digests, 346/346 logs valid | p4-10, p8-08 |
| Protection of information at rest (compute) | SC-28 | EBS encryption by default for every new volume | p4-10 |
| Access enforcement (account-wide) | AC-3 | S3 Block Public Access at the account level (all four settings) | p4-10 |
| Boundary protection | SC-7 | Private subnets with no internet route; default security group with no rules; no automatic public IPs (dev and prod checked) | p4-03, p8-09 |
| Baseline configuration (environments) | CM-2 | Dev and prod built from one module; the only differences are 4 reviewed inputs | p4-04 |
| System component inventory | CM-8 | Every resource carries Project, Environment, Owner, ManagedBy and Lab tags | p4-10 |
| Configuration monitoring (drift check) | CM-3, CM-6 | All three environments plan as no changes against AWS | p4-11 |
| Federated, short-lived CI credentials | IA-5, IA-9 | GitHub OIDC provider; `AssumeRoleWithWebIdentity`; 1-hour sessions; no stored keys | p5-04, p5-11 |
| Least privilege for CI | AC-6 | Plan role read-only plus state locks; apply role limited to VPC networking in us-east-2 and dev/prod state | p5-07 |
| Prohibit non-privileged users from executing privileged functions | AC-6(10) | Apply role can't call IAM or stop CloudTrail (simulator tests 4–5) | p5-07 |
| Separation of duties | AC-5 | Identity and audit roots applied only from the laptop; the pipeline can't change its own permissions | p5-07 |
| Access enforcement (CI trust) | AC-3 | Exact-match `sub`/`aud` trust; wrong branch and wrong role denied with real tokens | p5-10, p5-11 |
| Configuration change control (pipeline) | CM-3 | Ruleset `protect-main`: pull request and 6 checks required (5 in Phase 6, `trust-test` added in 8F), no bypass; direct push rejected | p6-08, p6-09, p6-29b, p8-14b |
| Impact analysis before change | CM-4 | Plan for dev and prod posted on every pull request; dev applied and checked before prod | p6-11, p6-21, p6-24 |
| Access restrictions for change (approval) | CM-5 | Prod environment: required reviewer, deploys from `main` only, admin bypass off | p6-05, p6-06, p6-23 |
| Developer testing and evaluation | SA-11 | fmt/validate and Checkov run on every pull request; failures block the merge | p6-15, p6-32, p6-33 |
| Configuration settings (scanner baseline) | CM-6 | Checkov findings fixed or accepted inline with a reason and review point | p6-26 |
| No embedded static authenticators (secret scanning) | IA-5(7) | gitleaks over the full history before going public and on every pull request | p6-01, p6-28 |
| Supply chain integrity | SR-3, SI-7 | Actions pinned to commit SHAs; gitleaks checksum-verified; provider lock file read-only in CI | p6-28 |
| Least privilege for workflow tokens | AC-6 | `contents: read` by default; OIDC and comment permissions only on the jobs that need them | p6-10 |
| Automated verification of configuration (drift check) | CM-6(1), SI-4 | Daily read-only plan of dev and prod; drift opens a GitHub issue, which closes when clean | p7-06, p7-12, p7-18, p7-19 |
| Baseline enforced, not just adopted | CM-2, CM-6 | Default security group declares no rules, so added rules show as drift and are revoked | p7-14, p7-16 |
| Least privilege for CI (security groups) | AC-6 | Apply role can revoke but not authorize security-group rules | p7-02, p7-16 |
| Least privilege proven in a live run | AC-6 | A merged change needing `ec2:CreateDhcpOptions` was denied; prod never started; nothing created | p7-27, p7-28 |
| Audit of denied actions | AU-2, AU-12 | CloudTrail recorded the denied `CreateDhcpOptions` call with the pipeline role and source IP | p7-29 |
| Configuration change control (rollback) | CM-3 | Failed change rolled back with a revert pull request through the same checks and approvals | p7-30, p7-31 |
| Concurrent-change protection | CM-3 | A held state lock stops the drift job, which fails without raising a false drift issue | p7-20, p7-21 |
| System recovery and reconstitution | CP-10, CM-2(2) | Dev destroyed and rebuilt from code with no manual steps; re-plan and drift run show no changes | p7-35, p7-37, p7-38 |
| Least functionality: unused public network removed | CM-7, SC-7 | AWS default VPC (public subnets, unrestricted default security group, outside Terraform) deleted; only managed VPCs remain | p8-11, p8-12 |
| Recovery tested (no formal contingency plan in this lab) | CP-4 | The rebuild and every drill were run against the live environment and recorded | p7-33..p7-38b |
| Least privilege for CI (plan role) | AC-6 | `ReadOnlyAccess` replaced by 8 EC2 reads in us-east-2 plus dev/prod state and locks; 14/14 allows and 16/16 denies in the simulator | p8-02, p8-04 |
| Review of privileges | AC-6(7) | The plan role's permissions were reviewed against what it actually called (CloudTrail) and the excess removed | p8-01, p8-05b |
| Testing of changes (permissions) | CM-3(2) | Policy validated and simulated before the apply; a permission test on every pull request (required check since 8F) blocks the merge if the role is allowed more than intended | p8-02, p8-07, p8-07b, p8-14b |

**CIS AWS Foundations Benchmark alignment (Phase 4):** CloudTrail enabled (single-Region; deviation documented above), CloudTrail log file validation enabled, S3 Block Public Access at the account level, EBS default encryption enabled, and the default security group restricts all traffic (in every VPC in the Region since 8C removed the AWS default VPC, whose default security group did not). Not yet covered: VPC flow logs, CloudTrail encryption with KMS, CloudTrail integration with CloudWatch Logs.

## 11. Cost by design

This lab was designed to cost almost nothing to run, and to show where cloud bills usually come from.

**Guardrails in place**

- A monthly budget with email alerts, managed in Terraform (imported from the console in Phase 4E) and filtered so the promotional credit can't hide real spend.
- Every resource tagged with `Project`, `Environment`, `Owner`, `ManagedBy` and `Lab`, so spend can be traced to a lab and an environment (Lab 6 builds on this).
- The pipeline can't create compute, NAT gateways or Elastic IPs: the apply role has no permission to (Phase 7D-2 proved a missing permission stops the apply before anything is created).

**Costs deliberately avoided** (us-east-2 on-demand prices from the AWS Price List API, December 2026; 730 hours a month)

| Common choice | What it would cost | What this lab does instead |
| --- | --- | --- |
| A NAT gateway per Availability Zone so private subnets can reach the internet | $0.045/hour each (about $32.85/month), so about **$65.70/month** for two, plus $0.045 per GB processed | Private subnets have no internet route; nothing in them needs one yet |
| Public IPv4 addresses on resources | $0.005/hour each (about $3.65/month), even when idle | No automatic public IPs (`map_public_ip_on_launch = false`); no Elastic IPs |
| CloudTrail data events, or a second trail | Charged per event / per extra copy | One trail with management events only (the first copy is free) |
| KMS customer-managed keys for state and logs | About $1/month per key plus requests | SSE-S3 (AES-256) for now; KMS planned with Lab 5 |
| Paid CI runners | Billed per minute on private repositories | Public repository with standard GitHub-hosted runners |

**Actual spend:** within the AWS Free plan credit (checked in Cost Explorer, December 2026). Lab measurement.

**Hidden-cost check:** the prod VPC holds 0 NAT gateways and 0 network interfaces, and the account has 0 Elastic IPs ([p8-09](evidence/p8-09-prod-network-verified.txt)).

## 12. Cleanup

- Phases 1–2 created no AWS resources.
- **Phase 4 resources are kept after Lab 1** (they cost almost nothing, and Lab 2 deploys into them). To remove them: `terraform destroy` in `envs/prod`, then `envs/dev`. For `envs/account`, decide first whether to keep the trail and the budget; the trail bucket must be emptied (all object versions) before it can be deleted.
- **Phase 7:** the dev network was destroyed and rebuilt from code (7E). Removal was confirmed with the EC2 API, not only a tag search: the tagging index still listed the deleted default security group for a while. The drill branches were deleted after their pull requests closed; the 7D-2 resource was never created.
- **End of Lab 1 (8D):** everything left is listed in [p8-13](evidence/p8-13-end-of-lab-inventory.txt) and kept on purpose; nothing bills by the hour. Saved plan files are deleted after each apply (they can hold state values).
- **Phase 8C:** the AWS default VPC was deleted with the CLI (it was never in Terraform). To restore one if a tool needs it: `aws ec2 create-default-vpc` (new IDs, same layout). Tools that assume a default VPC, such as Packer, must be given a subnet instead (Lab 2).
- **Phase 5 identity is kept** (no cost; the pipelines use it). To remove: `terraform destroy` in `ci-identity/`, then delete the `AWS_ACCOUNT_ID` repository secret.
- **The state bucket is intentionally kept**: it's shared infrastructure that every later lab's state will use, and it costs almost nothing.
- To remove it at the very end of the portfolio: migrate or delete all state that uses it, remove `prevent_destroy`, empty every object version, then `terraform destroy` in `bootstrap/`.

## 13. Results: before and after

| Area | Before Lab 1 | After Lab 1 (lab measurements) |
| --- | --- | --- |
| Human access | A new account; console access only | Google sign-in with 2-Step Verification and a passkey; CLI through short-lived `aws login` credentials; **0** IAM users or access keys |
| Infrastructure | Nothing in code | Account baseline, dev and prod networks, state bucket and CI identity all in Terraform; all **5** roots plan as **no changes** at the end of the lab ([p8-13](evidence/p8-13-end-of-lab-inventory.txt)) |
| Rebuild | Not possible | Dev destroyed (**13**) and rebuilt (**13**) from code alone; re-plan and drift check clean |
| Delivery | Manual | Every change through a pull request with **6** required checks; dev applies on merge, prod after approval; direct pushes to `main` rejected |
| CI credentials | — | GitHub OIDC: **no stored AWS keys**; two roles, each least privilege and tested (plan role **14/14** allows, **16/16** denies; regression test on every PR) |
| Security gates | — | Open-SSH change, fake secret and formatting error each **blocked from merging**; a change needing a missing permission was **denied** before anything was created |
| Drift | Unknown | Daily check; a console change was detected, repaired through the pipeline and the issue closed automatically |
| Audit | No trail | CloudTrail with log file validation: **68/68** digest and **346/346** log files valid |
| Network exposure | AWS default VPC with public subnets and an open default security group | Default VPC removed; only managed VPCs, private subnets with no internet route, default security groups with **0** rules |
| Cost | — | Guardrails in code; nothing billable by the hour; within the Free plan credit |

## 14. Lessons learned

- Check what already exists before installing.
- Securing the identity provider secures every system that trusts it, and concentrates risk in it.
- A control that exists isn't the same as a control that works: the budget alert needed email verification.
- Verify a server's fingerprint before trusting it.
- Read the plan summary first, especially "to destroy", and apply only the plan you reviewed.
- Verify a migration (object present, state list, plan = no changes) before deleting the old copy.
- Prove a control with the provider's own answer, not just the tool's success message, and test it by trying to break it (the lock test).
- When a step doesn't behave as expected, check the evidence before moving on: the first lock-test method didn't actually hold a lock.
- Discover what exists before writing code for it (read-only checks first).
- An import plan is the riskiest plan: Terraform will "correct" the live resource to match the code. Read every changed line, not just the summary.
- One module, many environments: reviewing the diff between environments is faster and safer than reviewing two separate builds.
- Keep secrets and personal data out of code by design (git-ignored tfvars plus a committed example), not by remembering to redact.
- Match trust conditions to what the identity provider actually sends: decode a real token, don't rely on older documentation.
- A test that only expects "denied" can't prove a policy is right; include a case that must be allowed.
- `implicitDeny` and `explicitDeny` have different causes; an unexpected explicit deny means another policy layer (here an SCP) is involved.
- Prove least privilege with the IAM policy simulator before the pipeline ever runs.
- An empty search result proves nothing until the pattern has matched a known positive; and text scanners can't read screenshots, so check images too.
- A settings page shows what was clicked, the API shows what was saved.
- A control isn't proven until it has been seen to fail: the formatting and Checkov gates were each tested with a change that had to be blocked.
- A green plan is not a safe change: the open-SSH change planned cleanly. The scanner plus a required check is what stopped it.
- Require the gate job, not just matrix jobs: a skipped matrix job never reports its expanded check names.
- Log masking doesn't apply to text a workflow posts; redact before the text leaves the job.
- Approve prod based on what dev did, even when nothing changed.
- When no workflow runs at all, suspect GitHub before your own YAML: one bad file breaks one workflow, not all of them.
- A scanner's value is the triage: fix what's real and cheap, accept the rest per rule and resource with a reason, never switch the scanner off.
- Test the detector with a known change before trusting it: the drift check missed a security-group rule until "no rules" was declared, not just left unset.
- A failure the developer can't read is only half a control: gitleaks blocked the secret but didn't say where until `--verbose`.
- An error is not drift: alert on what changed, fail loudly on what broke, and never mix the two.
- A green plan doesn't promise a green apply when plan and apply use different roles; `needs: dev` keeps a failed change out of prod.
- A failing pipeline is not a reason to widen permissions: diagnose, then revert.
- Give the IAM simulator the same context as the real call, or you may be looking at the wrong policy.
- A status message must report what it claims to report: the apply summary used the job's status, not the apply's.
- Infrastructure IDs are disposable; rebuilding from code is the proof that nothing important was done by hand.
- Build a least-privilege policy from what the identity actually called (CloudTrail), not from what it might need.
- Test what a role must **not** do, and keep testing it: a permission that quietly widens again breaks nothing, so only a deny test notices.
- A "deny" test must check *why* the call failed: "not found" or a typo is not a denial.
- A control that was switched on is not the same as a control that was exercised: log validation was enabled in Phase 4 but only proven in 8B.
- Cost is a design decision: say what was avoided and why, not only what was spent.
- Resources the provider creates for you are still your attack surface: find them, then manage or remove them.

## 15. Next

**Lab 1 is complete.** Next is **Lab 2: a highly available, self-healing web tier**, deployed into these networks through the same pipeline.

**Future improvements for this foundation (each recorded, none started):**
- Replace the CLI's full-access role with narrower human roles through IAM Identity Center (Lab 5; needs a decision about this account type).
- Encrypt state and audit logs with KMS keys; send CloudTrail to CloudWatch Logs with alerts (Labs 4 and 5).
- VPC flow logs (Lab 4).
- Real-time drift and pipeline alerts instead of GitHub issues only (Lab 4).
- Pin CIS item numbers to a named benchmark version (Lab 5).
