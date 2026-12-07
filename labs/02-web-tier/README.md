# Lab 2: Highly Available, Self-Healing Web Tier

> **Status: in progress (started 2026-12-07).** Phases 1 (design) and 2 (app and Ansible, tested locally) complete; Phase 3 (golden image with Packer) next. Sections marked *planned* describe the design, not results; they are filled in from what is actually built and tested.
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** a web application running on one hand-configured server goes down when that server fails, cannot absorb a traffic spike, and cannot be rebuilt identically.
- **What this lab builds (planned):** a golden machine image (AMI) built by Packer and configured by Ansible; an Application Load Balancer in front of an Auto Scaling group of 2 to 4 servers across two Availability Zones; servers in private subnets with no SSH, no public IP and no NAT gateway, administered only through AWS Systems Manager Session Manager; load tests and failure drills that measure how the tier recovers.
- **Results (lab measurements):** *to be filled in from tested results.*

## 2. Why this lab: the problem and the evidence

**Job-market evidence.** In my analysis of 2,385 US cloud job postings (HiringCafe, November 2026), **AWS** appeared in 52% of postings, **Python** in 40%, **Terraform** in 38%, **Linux** in 14%, **Ansible** in 11% and **CI/CD** in 11%. See the [portfolio README](../../README.md#how-these-labs-were-chosen) for the method.

**The production problem these skills solve.** Many applications still run on a single server that was set up by hand. When it fails, the service is down until someone notices and rebuilds it, and the rebuild rarely matches the original because nobody wrote down every change. A traffic spike has nowhere to go. SSH open to the internet, so administrators can log in, becomes a standing attack surface.

Requirements:
1. The service survives the loss of a server or of one Availability Zone without manual action.
2. Capacity grows and shrinks with load.
3. Every server is identical, built from one versioned image.
4. No SSH and no public IPs on servers; administrative access is audited.
5. Costs stay predictable: no NAT gateway, and billable resources exist only during working sessions.

## 3. Architecture

*Planned design; updated as built.* The web tier reuses the Lab 1 **dev** network (VPC, two public and two private subnets across two Availability Zones). Nothing in Lab 1 is changed.

```mermaid
flowchart TB
    user([User]) -->|HTTP :80| alb

    subgraph vpc["Lab 1 dev VPC (10.10.0.0/16), us-east-2"]
        subgraph pub["Public subnets (AZ a, AZ b)"]
            alb[Application Load Balancer]
        end
        subgraph priv["Private subnets (AZ a, AZ b)"]
            asg["Auto Scaling group (2 to 4)<br/>servers from the golden AMI<br/>no public IP, no SSH"]
            vpce["Interface endpoints (1 AZ)<br/>ssm, ssmmessages, ec2messages"]
        end
        s3gw[S3 gateway endpoint]
    end

    alb -->|health checks + traffic| asg
    asg --> vpce
    asg --> s3gw
    admin([Administrator]) -->|Session Manager| vpce

    packer[Packer + Ansible<br/>laptop] -.->|builds| ami[(Golden AMI)]
    ami -.->|launch template| asg
```

## 4. Design decisions

| # | Decision | Choice | Why |
| --- | --- | --- | --- |
| D1 | Code location | New root `labs/02-web-tier/`, state key `lab2/dev/terraform.tfstate` in the existing state bucket | Lab 1 stays unchanged; Lab 2 can be destroyed on its own |
| D2 | Network | Reuse the Lab 1 dev VPC, found by tag lookup; dev only | Reuses the network module's output; a prod copy would double cost and prove nothing new |
| D3 | Who applies | CI plans every pull request; apply and destroy run from the laptop per session | Apply on merge would create billable resources and leave them running. See [ADR-001](docs/adr/ADR-001-laptop-apply-for-session-lab.md) |
| D4 | Outbound access without NAT | Everything baked into the image; S3 gateway endpoint (free); interface endpoints for Session Manager | A NAT gateway costs $0.045 per hour plus $0.045 per GB. See [ADR-002](docs/adr/ADR-002-no-nat-gateway.md) |
| D5 | Endpoint placement | Interface endpoints in one Availability Zone | Halves endpoint cost; documented as a known limitation. See [ADR-003](docs/adr/ADR-003-endpoints-single-az.md) |
| D6 | Image build and instance type | Packer builds in a dev public subnet with a temporary public IP; the app uses only the Python standard library; servers are t4g.small (Arm) | Simplest way for the build to reach package repositories; no third-party packages to pull at runtime |

## 5. Prerequisites

- Lab 1 complete: state bucket, dev network, CI roles and pipelines.
- Workstation: Terraform 1.17.2, AWS CLI 2.42.6, **Packer 1.16.3** (HashiCorp apt repository), **Ansible core 2.21.7** (pipx). Planned: k6 (load testing) and the Session Manager plugin for the AWS CLI.

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design and prerequisites: decisions, prices, tools, README skeleton, ADRs | Complete (2026-12-07) |
| 2 | App and Ansible playbook, tested locally | Complete (2026-12-07) |
| 3 | Golden image with Packer | Planned |
| 4 | Web tier with Terraform; CI plan; first billable session | Planned |
| 5 | Load tests and failure drills | Planned |
| 6 | CloudWatch agent (optional) | Planned |
| 7 | Wrap-up: README, cleanup, controls, cost | Planned |

### Phase 1: design and prerequisites

**Goal:** settle the design and its costs before writing any infrastructure code, so the first billable session builds something already reviewed.

| Part | What was done | Result |
| --- | --- | --- |
| 1-A | Reviewed the roadmap design against the account as it now stands | Two corrections: Session Manager needs **three** interface endpoints, not two; the default VPC was deleted in Lab 1, so the image build must name a subnet |
| 1-B | Six design decisions (D1 to D6, section 4) | Agreed; the three with real trade-offs recorded as ADR-001 to ADR-003 in [`docs/adr/`](docs/adr/) |
| 1-C | List prices checked with the AWS Price List API (us-east-2, 2026-12-07) | Running estimate about $0.11 per hour (section 11) |
| 1-D | Endpoint requirements checked against the [Systems Manager VPC endpoint documentation](https://docs.aws.amazon.com/systems-manager/latest/userguide/setup-create-vpc.html) | AWS lists `ssm`, `ssmmessages` and `ec2messages`; SSM Agent 3.3.40.0 and later prefers `ssmmessages`, so dropping `ec2messages` is left as a test, not assumed |
| 1-E | Workstation tools | Packer 1.16.3 installed from HashiCorp's signed apt repository; Ansible core 2.21.7 installed with pipx (isolated Python environment) |

No AWS resources were created in this phase.

### Phase 2: app and Ansible playbook, tested locally

**Goal:** write the web app and the configuration that turns a plain Amazon Linux 2023 server into a web server, and prove both on the laptop before any image is built. No AWS resources; cost $0.

```
ansible/
├── playbook.yml            # applies the baseline and webapp roles
├── requirements.yml        # ansible.posix collection (sysctl module)
├── .ansible-lint           # profile: production (strictest built-in)
├── roles/
│   ├── baseline/           # OS hardening drawn from CIS guidance for AL2023
│   └── webapp/             # app user, app files, settings, systemd unit
└── tests/
    ├── test_app.py         # 5 tests: the app as a real process over HTTP
    ├── container-test.sh   # the playbook against an AL2023 container
    └── container-inventory.yml
```

| Part | What was done | Result |
| --- | --- | --- |
| 2-A | Design agreed; Docker Desktop's WSL integration enabled for Ubuntu; `ansible-lint` installed (pipx) | Docker 29.10.1, ansible-lint 26.11.1 |
| 2-B | **App** (`roles/webapp/files/app.py`): Python standard library only, port 8080; `/` shows the instance ID and Availability Zone from IMDSv2 (token first); `/health` for the load balancer; a fault switch (`APP_HEALTH_FAULT=1` makes `/health` return 500) for the Phase 5 rollback drill; one JSON log line per request; clean stop on SIGTERM; `Server: webapp` hides the Python version | 5/5 tests pass; Olu ran it by hand: `/health` 200, `/` served, `/admin` 404; with the fault switch `/health` 500 while `/` still worked |
| 2-C | **`webapp` role**: system user with no login shell; app owned by root and read-only to others; settings file readable only by root and the `webapp` group; a systemd unit with a sandbox (no new privileges, empty capability set, read-only file system, private `/tmp` and devices, kernel and clock protected, IPv4/IPv6 sockets only) | `systemd-analyze verify`: no findings |
| 2-D | **`baseline` role**: 22 kernel network and memory settings; 7 unused kernel modules blocked (rare file systems, USB storage); core dumps off; login banners; `/etc/shadow` and `/etc/gshadow` mode 0000; `auditd` installed and enabled; SSH server **disabled at boot** but not stopped (Packer may still be connected over SSH while it builds) | ansible-lint production profile: 0 failures, 0 warnings |
| 2-E | **Container test**: fresh `amazonlinux:2023` container; packages the real server image already has added first; playbook run twice; 8 checks on the result; the app started as the `webapp` user with its settings file | **12/12 passed** on Olu's machine: second run `changed=0` (idempotent); app served on the OS's Python 3.9.25; the `webapp` user could not modify the app ([p2-01](evidence/p2-01-container-test.txt)) |

**What the container test does not prove:** that systemd starts the service, `auditd` runs and the kernel settings take effect, because containers have none of these. Those run for real on Packer's build server in Phase 3. Two settings from the original plan live elsewhere: **IMDSv2** is enforced by the launch template (Phase 4), not from inside the server; **OS security updates** are applied in the Packer build (Phase 3), just before the image is saved.

## 7. Testing and validation

| Test | Phase | Result |
| --- | --- | --- |
| App tests (`tests/test_app.py`): health 200, fault switch 500, page, 404, clean stop | 2 | 5/5 pass ([p2-02](evidence/p2-02-app-tests-and-lint.txt)) |
| `ansible-playbook --syntax-check`; `ansible-lint` production profile | 2 | OK; 0 failures, 0 warnings, 14 files ([p2-02](evidence/p2-02-app-tests-and-lint.txt)) |
| Playbook against Amazon Linux 2023 container, run twice | 2 | 12/12 checks; second run `changed=0` ([p2-01](evidence/p2-01-container-test.txt)) |

*Planned:* k6 baseline against one instance, then the same test against the Auto Scaling group (p95 latency and error rate for both).

## 8. Failure and recovery

*Planned drills:* terminate an instance during a load test; remove one Availability Zone from the group; ship an image with a broken health endpoint so the instance refresh stops and rolls back; troubleshoot targets stuck unhealthy, an instance missing from Session Manager, and a scaling policy that never fires.

### Problems hit during the build

| Phase | Symptom | Cause | Fix |
| --- | --- | --- | --- |
| 2 | `ansible-lint`: `syntax-check[unknown-module]: couldn't resolve module/action 'ansible.posix.sysctl'` | ansible-lint runs in its own pipx environment and can't see collections installed with Ansible | Declare the collection in `requirements.yml` (version range pinned); ansible-lint installs it from there, and the dependency is documented |
| 2 | A local commit held 232 files instead of 14; the staged scan flagged email addresses | ansible-lint had downloaded the collection **into the repository folder** (`.ansible/`), and Python wrote a `__pycache__`; the scan and the commit ran in one chained command, so the commit happened anyway | Caught before any push. `.ansible/`, `__pycache__/` and `*.pyc` added to `.gitignore`, files removed from the index, commit amended to the 14 intended files. Lesson: run the scan as its own step and read the hits and the file count before committing |
| 2 | Container test, first run: `[Errno 2] No such file or directory: '/etc/sysctl.d/.ansible_m_sysctl_….conf'` | The minimal container image has no `/etc/sysctl.d`; a real server does | The roles now create `/etc/sysctl.d`, `/etc/modprobe.d`, `/etc/security/limits.d` and `/etc/systemd/system` if missing (no change on a real server) |

## 9. Security considerations

*Planned:* no SSH and no public IPs on servers; IMDSv2 required; the app security group accepts traffic only from the load balancer's security group; encrypted volumes; a least-privilege instance role. **Known limitation:** the load balancer serves plain HTTP, because a TLS certificate needs a domain this lab does not buy.

## 10. Controls and compliance

*Planned mapping (rows added to [the control matrix](../../docs/compliance/control-matrix.md) as each control is built and verified):* CM-6, CM-7, SC-7, AC-17, SI-2, SC-28, with CIS Amazon Linux 2023 items pinned to a named benchmark version.

## 11. Cost by design

List prices verified with the AWS Price List API for us-east-2 on 2026-12-07:

| Item | Price | While running |
| --- | --- | --- |
| Application Load Balancer | $0.0225 per hour + $0.008 per LCU-hour | about $0.031 per hour at lab traffic |
| Load balancer public IPv4 (one per AZ) | $0.005 per hour each | $0.010 per hour |
| t4g.small, Linux, on demand | $0.0168 per hour | 2 × = $0.034 per hour |
| Interface endpoint | $0.01 per hour per AZ | 3 × 1 AZ = $0.030 per hour |
| gp3 volume | $0.08 per GB-month | 2 × 8 GB ≈ $0.002 per hour |
| **Estimated total** | | **about $0.11 per hour; a 3-hour session about $0.33** |

**Costs deliberately avoided:** NAT gateway ($0.045 per hour plus $0.045 per GB); interface endpoints in a second AZ.
**Hidden cost:** the AMI's snapshot ($0.05 per GB-month, about $0.40 per month) exists until the AMI is deregistered.
**Actual spend:** *recorded per session in [the cost log](../../docs/cost-log.md).*

## 12. Cleanup

*Planned, every session:* `terraform destroy`, then confirm `terraform state list` is empty and the EC2 console shows no instances, volumes, load balancers or endpoints left. At the end of the lab: deregister the AMI and delete its snapshots.

## 13. Results: before and after

*To be filled in.*

## 14. Lessons learned

*To be filled in.*

## 15. Next

*To be filled in.*
