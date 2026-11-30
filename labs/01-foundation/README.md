# Lab 1: Terraform Foundation and Keyless CI/CD

> **Status: in progress.** Phases 1–2 complete (account security and workstation setup). Phase 3 onward (Terraform state, modules, CI/CD, drift detection) is next.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** teams that build AWS resources by hand in the console, and deploy with a long-lived admin access key, end up with environments nobody can rebuild and a key that can leak.
- **What this lab builds:** a secured AWS account, a workstation that reaches AWS and GitHub without stored passwords or keys, then (Phase 3+) Terraform-managed infrastructure deployed by a keyless GitHub Actions pipeline.
- **Results so far:** zero long-lived credentials for people: AWS access uses short-lived role credentials; GitHub access uses a passphrase-protected SSH key.

## 2. Why this lab: the problem and the evidence

**Job-market evidence.** In my analysis of 2,385 US cloud job postings (HiringCafe, November 2026), **infrastructure as code** appeared in 42% of postings, **Terraform** in 38%, and **identity** skills (IAM, SAML/OIDC, SSO, RBAC) in 20%. See the [portfolio README](../../README.md#how-these-labs-were-chosen) for the method.

**The production problem these skills solve.** When infrastructure is built by clicking through the console, environments drift apart (staging no longer matches production), changes go unreviewed, and nobody can say what a rebuild would take. Pipelines often authenticate with a permanent admin access key stored as a repository secret; if it leaks, an attacker has lasting access.

Requirements:
1. Strong, phishing-resistant sign-in for every human identity.
2. No long-lived credentials, for people or automation.
3. Infrastructure defined in code, reviewed and repeatable (Phase 3+).
4. A cost alert in place before any resources exist.

## 3. Architecture (Phases 1–2)

```mermaid
flowchart LR
    G["Google account<br/>2-Step Verification + passkey"] -->|"identity provider"| AWS["AWS project: olaolu-aws-project<br/>us-east-2"]
    G -->|"social login"| GH["GitHub<br/>Olaolu-Ohiomoba (+ 2FA)"]
    subgraph PC["Windows PC"]
        U["WSL 2 / Ubuntu 24.04<br/>AWS CLI · Terraform · Git"]
    end
    U -->|"aws login<br/>short-lived role credentials"| AWS
    U -->|"SSH (Ed25519 key + passphrase)<br/>host fingerprint verified"| GH
    AWS --- B["Budget alert<br/>$10/month"]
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

## 5. Prerequisites

Windows 10/11 with WSL 2, an AWS account, a Google account with 2-Step Verification, a GitHub account with 2FA.

## 6. Implementation

### Phase 1: secure the account

1. Created the AWS account (Free plan) with Google sign-in.
2. Enforced MFA through Google 2-Step Verification with a passkey.
3. Created a $10/month cost budget with email alerts.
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

## 7. Troubleshooting log

| Symptom | Cause | Fix |
| --- | --- | --- |
| `wsl --install -d ubuntu` → `Wsl/InstallDistro/ERROR_ALREADY_EXISTS` | Ubuntu was already installed | Checked the existing install (`wsl -l -v`: VERSION 2) instead of reinstalling |
| `aws login` → `gio: ... Operation not supported` | WSL can't open the Windows browser | Copied the sign-in link printed above the `gio:` line into the Windows browser |
| Budget email verification "Pending" | Recipients added after 2026-09-30 must verify before alerts send | Verify via "Resend verification" (**open item**) |
| `wsl -l -v` output saved with spaces between letters | Windows wrote UTF-16 text | Saved with `Out-File -Encoding utf8` and removed stray null characters |

## 8. Security considerations

- No long-lived credentials: no IAM users or access keys; GitHub uses an SSH key protected by a passphrase.
- **Accepted risk:** the CLI session uses `AccountFullAccessRole` (full access to the project account). Compensating controls: Google 2-Step Verification with a passkey, and credentials that expire. To be narrowed in Lab 5.
- Account IDs and personal email addresses are redacted from all evidence.

## 9. Controls and compliance

This lab **implements controls aligned to** the frameworks below; it is not a compliance certification.

| Control | NIST SP 800-53 Rev. 5 | How it is enforced | Evidence |
| --- | --- | --- | --- |
| Multi-factor authentication for privileged access | IA-2(1) | Google 2-Step Verification with a passkey gates AWS and GitHub sign-in | p1-01 |
| No long-lived authenticators | IA-5 | `aws login` short-lived role credentials; no IAM users or access keys | p2-03 |
| Least privilege (accepted risk) | AC-6 | Full-access role documented as an accepted risk with compensating controls; to be narrowed in Lab 5 | p2-03 |
| Software integrity | SI-7 | Terraform installed from a signed vendor repository | p2-04 |
| Session authenticity (server identity verified) | SC-23 | GitHub's SSH host fingerprint checked against the published value | p2-05 |
| Cost guardrail | Not a NIST control (governance practice) | $10/month budget with alerts | p1-02 |

## 10. Cost

Phases 1–2: **$0.00** (no billable resources). See [cost log](../../docs/cost-log.md).

## 11. Cleanup

Nothing to clean up yet: no AWS resources have been created.

## 12. Lessons learned (so far)

- Check what already exists before installing.
- Securing the identity provider secures every system that trusts it, and concentrates risk in it.
- A control that exists isn't the same as a control that works: the budget alert needed email verification.
- Verify a server's fingerprint before trusting it.

## 13. Next

Phase 3: Terraform remote state in S3 (native locking), reusable modules, and the first resources.
