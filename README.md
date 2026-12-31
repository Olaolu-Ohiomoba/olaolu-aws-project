# olaolu-aws-project: Cloud Engineering Lab Portfolio

Hands-on, production-style cloud engineering labs on **AWS**, built by **Olaolu Ohiomoba** to demonstrate infrastructure as code, CI/CD, security, identity, observability, cost control and disaster recovery.

> **These are labs, not production systems.** Every number in this repository is a **lab measurement**.

## How these labs were chosen

I analysed **2,385 US cloud job postings** (HiringCafe, November 2026; the top 70 results pages for "cloud", using each posting's skill tags) to find what employers ask for most, then built each lab around a common production problem that those skills solve.

| Skill or area | Share of postings |
| --- | --- |
| AWS | 52% |
| Azure | 47% |
| Infrastructure as code (any tool) | 42% |
| Python | 40% |
| Terraform | 38% |
| Kubernetes | 29% |
| Identity (IAM, Entra ID, SAML/OIDC, RBAC, SSO) | 20% |

Method notes: a large sample of the most relevant postings, not all listings; skill tags mostly capture tools, so frameworks such as NIST are undercounted.

## Labs

| # | Lab | Problem it solves | Status |
| --- | --- | --- | --- |
| 1 | [Terraform foundation and keyless CI/CD](labs/01-foundation/) | Hand-built, unreviewed infrastructure and long-lived cloud keys | **Complete** (2026-12-04): Terraform remote state, dev/prod networks and an account baseline in code; keyless GitHub Actions pipelines with security gates and prod approval; drift detection, failure drills and a rebuild from code; least-privilege CI roles |
| 2 | [Highly available, self-healing web tier](labs/02-web-tier/) | A single server that fails under load | **Complete** (2026-12-07 to 2026-12-10): hardened golden image (Packer + Ansible, checks on a real server, no inbound port); web tier with Terraform (load balancer, Auto Scaling across 2 AZs, no SSH, no NAT gateway); load tests and failure drills: self-healing, zero-downtime releases, automatic rollback of a broken release, plus a rollback runbook; build checks in CI; nothing left in AWS |
| 3 | [Kubernetes platform: limits, autoscaling, GitOps](labs/03-kubernetes/) | Runaway workloads and unsafe releases | **In progress** (started 2026-12-18): design complete (scope, 5 ADRs); cluster built from code each session with pinned, checksum-verified tools; NetworkPolicy enforcement proven (6 of 6 checks); shell scripts and pins checked in CI; the app and a leaking test job as distroless, non-root images, built, smoke-tested and Trivy-scanned on every pull request (a fixable HIGH blocked in a failure test), published from `main` only and run by digest under Pod Security `restricted`; a Helm chart that installs only by digest, and team namespaces with quotas, default limits, deny-by-default networking and Pod Security `restricted`, proven by 16 checks on a throw-away cluster in CI on every pull request (a deleted rule turned it red in a failure test); Argo CD installs the platform, Kyverno, its policies and the app from Git and undoes manual changes, Kyverno admits only this registry's images by digest with explicit limits and fails closed (a scale-to-zero gap found by a drill and closed), policies tested in CI with good and bad examples; read-only access for people with short-lived certificates (34-check test in CI), an autoscaler (2 to 4 pods under load, 0 errors), and drills under load: a rollout gap found and fixed (30 of 30,001 requests dropped, then 0), a bad release stopped and rolled back with `git revert`, a leaking job contained. Next: optional stretch, EKS session, wrap-up |
| 4 | Observability and incident response | Outages found by customers first | Planned |
| 5 | Identity, least privilege and auto-remediation | Excessive access and undetected misconfiguration | Planned |
| 6 | [FinOps: cost guardrails and a cost janitor](labs/06-finops/) | Surprise cloud bills | **Complete** (2026-12-12 to 2026-12-16): a tag standard enforced by a custom CI rule (tag coverage 0 → 21 of 22 resources); a cost estimate on every pull request (Infracost); earlier budget alerts and a $1-a-day tripwire; a daily cost janitor (Python Lambda) that cleans up dev waste after a 20-hour grace period, limited by IAM to dev-tagged resources and proven with a planted-waste drill (3 removed, 3 that had to survive untouched, every change in CloudTrail); kept running after the lab |
| 7 | Backup, disaster recovery and region rebuild | Untested backups | Planned |
| 8 | Azure landing zone governance (optional) | An ungoverned Azure subscription | Planned |

## Approach

- **Everything as code:** Terraform, reviewed through pull requests; `main` accepts changes only through a pull request that passes format, plan, Checkov and gitleaks checks.
- **No long-lived credentials:** people sign in with short-lived credentials (`aws login`); pipelines use OIDC federation.
- **Security and compliance built in:** each lab maps its controls to NIST SP 800-53 Rev. 5 and CIS Benchmarks ("implements controls aligned to", never "certified"); see the [control matrix](docs/compliance/control-matrix.md).
- **Cost-aware:** each lab states its guardrails and the costs it avoids by design; labs with billable resources run in sessions and are destroyed afterwards, with their spend logged in [docs/cost-log.md](docs/cost-log.md).
- **Operated, not just built:** each lab includes deliberate failures, troubleshooting and recovery.

## Repository layout

```
.
├── README.md              # this index
├── .github/workflows/     # PR checks, apply on merge (dev, then prod after approval)
├── docs/
│   ├── cost-log.md        # spend for labs with billable resources (Lab 2 onward)
│   └── compliance/
│       └── control-matrix.md  # NIST 800-53 / CIS mapping across all labs
├── modules/               # reusable Terraform modules (network, account-baseline, github-oidc)
└── labs/
    └── 01-foundation/
        ├── README.md      # the lab's story, start to finish
        ├── bootstrap/     # Terraform: the remote state bucket
        ├── envs/          # account, dev and prod configurations
        ├── ci-identity/   # GitHub OIDC provider and CI roles (laptop-only)
        └── evidence/      # screenshots and terminal output proving each claim
```
