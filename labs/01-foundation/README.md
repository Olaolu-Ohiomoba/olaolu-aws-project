# Lab 1: Terraform Foundation and Keyless CI/CD

> **Status: in progress.** Phases 1–4 complete: account security, workstation setup, Terraform remote state in S3, and reusable modules deploying dev and prod networks plus an account-wide security baseline. Next: a keyless GitHub Actions pipeline (OIDC) and drift detection.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** teams that build AWS resources by hand in the console, and deploy with a long-lived admin access key, end up with environments nobody can rebuild and a key that can leak.
- **What this lab builds:** a secured AWS account; a workstation that reaches AWS and GitHub without stored passwords or keys; Terraform-managed infrastructure with its state in a hardened, versioned, encrypted, locked S3 bucket; then (next phases) a keyless GitHub Actions pipeline.
- **Results so far (lab measurements):**
  - Zero long-lived credentials for people: AWS access uses short-lived role credentials; GitHub uses a passphrase-protected SSH key.
  - State bucket created from code: plan reviewed (**7 to add, 0 to destroy**), applied from the saved plan, then **7 of 7 security controls confirmed by AWS's own API responses**.
  - State locking proven: a second Terraform run was **refused** while the first held the lock.
  - One network module deployed **two environments** (dev, prod); the only differences between them are **4 reviewed input lines**.
  - Account baseline in code: CloudTrail with log file validation, EBS encryption by default, account-wide S3 Block Public Access, and the console-built budget **imported** without changing its settings (**1 imported, 10 added, 1 changed (tags only), 0 destroyed**).
  - All three environments (account, dev, prod) plan as **no changes** against AWS.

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

    GH["GitHub repo<br/>olaolu-aws-project (private)<br/>sign-in via Google + 2FA"]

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

**Repository layout:**
```
modules/                            # reusable; later labs use them too
├── network/                        # VPC, subnets, route tables, locked default SG
└── account-baseline/               # CloudTrail + log bucket, EBS default encryption, S3 BPA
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
| Repository private until Lab 1 is reviewed | A public repository exposes its whole history | Made public after a secret scan |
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
| 2.6 | Private repository created; first commit pushed after a secret scan | [p2-06-github-repo.png](evidence/p2-06-github-repo.png) |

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

## 9. Security considerations

- No long-lived credentials: no IAM users or access keys; GitHub uses an SSH key protected by a passphrase.
- **Accepted risk:** the CLI session uses `AccountFullAccessRole` (full access to the project account). Compensating controls: Google 2-Step Verification with a passkey, and credentials that expire. To be narrowed in Lab 5.
- State can contain sensitive values, so it lives only in the private, encrypted, TLS-only bucket. `*.tfstate`, `.terraform/` and saved plans are excluded by `.gitignore`.
- A stuck lock is cleared with `terraform force-unlock <ID>` only after confirming no run is in progress.
- Account IDs and personal email addresses are redacted from all evidence.
- Account activity is recorded by CloudTrail; the log bucket accepts writes only from this trail (`aws:SourceArn`), over TLS, and keeps logs for 365 days. Signed digest files make deleted or altered logs detectable.
- **Accepted risk:** the trail covers us-east-2 only. This account can't use other Regions, so no activity is unrecorded today; a standard account would use a multi-Region trail.
- **Known gap:** no VPC flow logs yet (Lab 4).
- The budget alert email is supplied from a git-ignored `terraform.tfvars`; only a placeholder example is committed.

## 10. Controls and compliance

This lab **implements controls aligned to** the frameworks below; it is not a compliance certification.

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
| Protection of audit information | AU-9 | Trail bucket: private, TLS-only, versioned, writable only by this trail; 365-day retention | p4-08, p4-10 |
| Integrity of audit logs | SI-7 | CloudTrail log file validation (signed digest files) | p4-10 |
| Protection of information at rest (compute) | SC-28 | EBS encryption by default for every new volume | p4-10 |
| Access enforcement (account-wide) | AC-3 | S3 Block Public Access at the account level (all four settings) | p4-10 |
| Boundary protection | SC-7 | Private subnets with no internet route; default security group with no rules; no automatic public IPs | p4-03 |
| Baseline configuration (environments) | CM-2 | Dev and prod built from one module; the only differences are 4 reviewed inputs | p4-04 |
| System component inventory | CM-8 | Every resource carries Project, Environment, Owner, ManagedBy and Lab tags | p4-10 |
| Configuration monitoring (drift check) | CM-3, CM-6 | All three environments plan as no changes against AWS | p4-11 |

**CIS AWS Foundations Benchmark alignment (Phase 4):** CloudTrail enabled (single-Region; deviation documented above), CloudTrail log file validation enabled, S3 Block Public Access at the account level, EBS default encryption enabled, and the default security group restricts all traffic. Not yet covered: VPC flow logs, CloudTrail encryption with KMS, CloudTrail integration with CloudWatch Logs.

## 11. Cost

| Phase | Billable resources | Cost |
| --- | --- | --- |
| 1–2 | None | $0.00 |
| 3 | One S3 bucket holding a ~13 KB state file plus versions | Estimated well under $0.01/month (storage and a few hundred requests); covered by the Free plan credit |
| 4 | Two VPCs (subnets, route tables, internet gateways: no charge); one CloudTrail trail (first copy of management events: no charge); trail log bucket; account settings (no charge) | Estimated under $0.10/month, mostly log storage; no NAT gateway and no public IPv4 addresses, which are the usual hidden VPC costs |

See the [cost log](../../docs/cost-log.md).

## 12. Cleanup

- Phases 1–2 created no AWS resources.
- **Phase 4 resources are kept while Lab 1 continues** (they cost almost nothing, and the pipeline phases deploy to them). To remove them: `terraform destroy` in `envs/prod`, then `envs/dev`. For `envs/account`, decide first whether to keep the trail and the budget; the trail bucket must be emptied (all object versions) before it can be deleted.
- **The state bucket is intentionally kept**: it's shared infrastructure that every later lab's state will use, and it costs almost nothing.
- To remove it at the very end of the portfolio: migrate or delete all state that uses it, remove `prevent_destroy`, empty every object version, then `terraform destroy` in `bootstrap/`.

## 13. Lessons learned (so far)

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

## 14. Next

Phase 5: keyless CI identity. A GitHub OIDC identity provider in AWS and two narrowly scoped roles (plan and apply), so GitHub Actions can run Terraform without any stored AWS keys.
