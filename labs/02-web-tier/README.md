# Lab 2: Highly Available, Self-Healing Web Tier

> **Status: complete (2026-12-07 to 2026-12-10).** Built, tested in three billable sessions, and destroyed; nothing from this lab is left running or stored in AWS. Phase 6 (CloudWatch agent) was optional and is deferred to Lab 4 (observability).
> Lab measurements only; not a production system.

## 1. Summary

- **Problem:** a web application running on one hand-configured server goes down when that server fails, cannot absorb a traffic spike, and cannot be rebuilt identically.
- **What this lab built:** a golden machine image (AMI) built by Packer and configured by Ansible; an Application Load Balancer in front of an Auto Scaling group of 2 to 4 servers across two Availability Zones; servers in private subnets with no SSH, no public IP and no NAT gateway, administered only through AWS Systems Manager Session Manager; load tests and failure drills that measure how the tier recovers.
- **Results (lab measurements):**
  - A crashed server was replaced with no human action in about **1 min 39 s**; users saw 1.65% errors for about 23 s.
  - Losing an Availability Zone (simulated) and scaling from 2 to 4 servers under load: **0 failed requests**.
  - A new image was released under load with **0 failed requests**; a deliberately **broken** image was stopped and **rolled back automatically**, also with 0 failed requests.
  - A Phase 4 finding (sshd running although disabled) traced to its root cause and fixed in the image; **nothing listens on port 22**.
  - About $0.11 per hour while running; no NAT gateway; nothing billable left after the lab. Section 13 has the before-and-after.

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

*As built and tested (Phases 3 to 5).* The web tier reuses the Lab 1 **dev** network (VPC, two public and two private subnets across two Availability Zones). Nothing in Lab 1 is changed.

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
    cw["CloudWatch<br/>CPU target tracking (50%)<br/>rollback alarm (unhealthy targets)"]

    alb -->|health checks + traffic| asg
    asg --> vpce
    asg --> s3gw
    admin([Administrator]) -->|Session Manager| vpce

    asg -.->|1-minute metrics| cw
    cw -.->|scale 2 to 4; stop a bad release| asg

    packer[Packer + Ansible<br/>laptop] -.->|builds| ami[(Golden AMI)]
    ami -.->|launch template version<br/>instance refresh| asg
```

## 4. Design decisions

| # | Decision | Choice | Why |
| --- | --- | --- | --- |
| D1 | Code location | New root `labs/02-web-tier/`, state key `lab2/dev/terraform.tfstate` in the existing state bucket | Lab 1 stays unchanged; Lab 2 can be destroyed on its own |
| D2 | Network | Reuse the Lab 1 dev VPC, found by tag lookup; dev only | Reuses the network module's output; a prod copy would double cost and prove nothing new |
| D3 | Who applies | CI plans every pull request (until the Phase 7 wrap-up, see below); apply and destroy run from the laptop per session | Apply on merge would create billable resources and leave them running. See [ADR-001](docs/adr/ADR-001-laptop-apply-for-session-lab.md) |
| D4 | Outbound access without NAT | Everything baked into the image; S3 gateway endpoint (free); interface endpoints for Session Manager | A NAT gateway costs $0.045 per hour plus $0.045 per GB. See [ADR-002](docs/adr/ADR-002-no-nat-gateway.md) |
| D5 | Endpoint placement | Interface endpoints in one Availability Zone | Halves endpoint cost; documented as a known limitation. See [ADR-003](docs/adr/ADR-003-endpoints-single-az.md) |
| D6 | Image build and instance type | Packer builds in a dev public subnet with a temporary public IP; the app uses only the Python standard library; servers are t4g.small (Arm) | Simplest way for the build to reach package repositories; no third-party packages to pull at runtime |

## 5. Prerequisites

- Lab 1 complete: state bucket, dev network, CI roles and pipelines.
- Workstation: Terraform 1.17.2, AWS CLI 2.42.6, **Packer 1.16.3** (HashiCorp apt repository), **Ansible core 2.21.7** (pipx). **Session Manager plugin 1.2.896.0** (AWS package, GPG signature verified; Phase 3). **k6 v2.4.0** (load testing; release checksum verified; Phase 5, [p5-01](evidence/p5-01-k6-install.txt)).

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design and prerequisites: decisions, prices, tools, README skeleton, ADRs | Complete (2026-12-07) |
| 2 | App and Ansible playbook, tested locally | Complete (2026-12-07) |
| 3 | Golden image with Packer | Complete (2026-12-08) |
| 4 | Web tier with Terraform; CI plan; first billable session | Complete (2026-12-08) |
| 5 | Load tests and failure drills | Complete (2026-12-09) |
| 6 | CloudWatch agent (optional) | Deferred to Lab 4 (observability), where logs and metrics are the subject |
| 7 | Wrap-up: cleanup, open question, runbook, CI checks, docs | Complete (2026-12-10) |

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

### Phase 3: golden image with Packer

**Goal:** build the image every Lab 2 server will launch from: Amazon Linux 2023 (Arm), OS updates, and the Phase 2 playbook, checked on a real server under systemd. Patching then means building a new image, never changing running servers (ADR-002). First Lab 2 phase that creates something in AWS.

```
packer/
├── plugins.pkr.hcl      # amazon >= 1.8.4, ansible >= 1.1.6
├── variables.pkr.hcl    # Region, t4g.small, subnet Name tag, source-image parameter
└── web.pkr.hcl          # build server, tunnel, IMDSv2, tags, provisioners, checks
```

| Part | What was done | Result |
| --- | --- | --- |
| 3-A | Decided how Packer reaches the build server: **SSH tunnelled through Session Manager** instead of SSH from Olu's IP | No inbound port is ever opened, even during builds; access is controlled by IAM and logged in CloudTrail |
| 3-B | Installed the Session Manager plugin; checked the package's GPG signature against the key and fingerprint AWS publishes before installing | Good signature, fingerprint match, version 1.2.896.0 ([p3-01](evidence/p3-01-session-manager-plugin.txt)) |
| 3-C | Wrote the template (read-only AWS lookups first: latest AL2023 Arm image, dev public subnets); `packer init`, `fmt`, `validate -evaluate-datasources` | Valid, after a credentials fix (section 8) ([p3-02](evidence/p3-02-packer-init-validate.txt)) |
| 3-D | First build | 8 min 30 s; all checks passed; AMI `olaolu-web-20261208-094830`; no temporary resources left ([p3-03](evidence/p3-03-packer-build-log.txt), [p3-04](evidence/p3-04-build-cleanup-and-ami.txt), [p3-05](evidence/p3-05-ami-console.png)) |

**How the build works:**

1. Packer looks up the newest Amazon Linux 2023 Arm image from AWS's public SSM parameter, and the subnet by its `Name` tag (IDs change when dev is rebuilt; names don't).
2. It creates a temporary key pair, security group and IAM role, and launches a t4g.small in a dev public subnet with a **temporary** public IP (needed for `dnf` and for reaching Systems Manager; the VPC has no NAT gateway).
3. It connects with SSH **inside a Session Manager tunnel**. With `ssh_interface = "session_manager"` and an instance profile, the plugin skips the SSH ingress rule, so the temporary security group has **no inbound rule at all** (confirmed in the plugin source, v1.8.4, `builder/ebs/builder.go`). The temporary role allows only the 11 SSM Agent actions the tunnel needs, not the broader `AmazonSSMManagedInstanceCore`.
4. It runs `dnf -y upgrade`, the Phase 2 playbook, then the checks below. Any failed check fails the build.
5. It removes Packer's login key, stops the server, saves the AMI (IMDSv2 required, encrypted by the account default, private), tags the AMI and its snapshot, and deletes every temporary resource.

**Checks on the real server (what the container test could not prove):**

| Check | Result |
| --- | --- |
| Playbook | `ok=20 changed=14 failed=0` |
| `webapp` under systemd | enabled, active; `/health` returns `ok` |
| `auditd` | enabled, active |
| SSH server at boot | disabled |
| Kernel settings | `ip_forward = 0`, `tcp_syncookies = 1`, `randomize_va_space = 2` |
| Instance metadata | IMDSv2 token request works; IMDSv1 refused with 401 |
| Leftovers after the build | 0 instances, security groups, key pairs, IAM roles, instance profiles, loose volumes, Elastic IPs |

**Resulting image:** `olaolu-web-20261208-094830`: arm64, IMDS support v2.0, private, encrypted 8 GB snapshot; tags include `SourceAMI` (the base image) and `AppVersion`, so any server can be traced to what it was built from. `dnf upgrade` found nothing to do: the base image was four days old.

### Phase 4: web tier with Terraform

**Goal:** turn the image into a running web tier: a load balancer across two Availability Zones in front of an Auto Scaling group of private servers, with no SSH and no NAT gateway. CI plans it on every pull request; it is applied and destroyed from the laptop per session (ADR-001). First billable Lab 2 session.

```
terraform/
├── backend.tf, versions.tf, providers.tf   # state lab2/dev/terraform.tfstate; default tags Lab=02-web-tier
├── variables.tf                            # Region, network name, endpoint AZ, app port, instance type, group size
├── data.tf          # lookups by tag/name: dev VPC, public/private subnets, private route table, newest olaolu-web-* image
├── security.tf      # 3 security groups, 6 rules, chained by security-group reference
├── iam.tf           # instance role: custom policy for the SSM Agent only
├── endpoints.tf     # S3 gateway endpoint + ssm, ssmmessages, ec2messages interface endpoints (one AZ)
├── compute.tf       # launch template (IMDSv2, no public IP, no key, encrypted gp3) + Auto Scaling group
├── alb.tf           # load balancer, target group (/health), HTTP listener
└── outputs.tf       # IDs, image, web_url
```

**How traffic flows:** internet → load balancer (port 80, public subnets in 2a and 2b) → servers (port 8080, private subnets, **only from the load balancer's security group**) → interface endpoints (port 443, **only from the servers' security group**) for Session Manager; S3 through the free gateway endpoint (prefix list). Nothing else is allowed in or out.

| Part | What was done | Result |
| --- | --- | --- |
| 4-A | Read-only checks: dev VPC and subnets by tag, private route table (local routes only), vCPU quota, prices | Matches the design. Two decisions: **4A-1** a custom instance policy (the SSM Agent's actions only) instead of the AWS managed `AmazonSSMManagedInstanceCore`; **4A-2** health check every 15 s, unhealthy after 2 failures (about 30 s to detect, at no extra cost) |
| 4-B, 4-C | Wrote the Terraform root (21 resources); every ID found by lookup, nothing hard-coded | `terraform plan`: 21 to add |
| 4-D | Checkov on the whole repo | 0 failed; 8 checks skipped inline, each with its reason and the production alternative (below) |
| 4-E | CI plans Lab 2: found the plan role's missing read actions from CloudTrail; added them to `olaolu-gha-plan` (laptop apply in `ci-identity`); PR workflow validates and plans `lab2-dev`; permission test gained 2 rows | validate-policy 0 findings; simulator 18/18 as expected ([p4-01](evidence/p4-01-plan-role-lab2-before-apply.txt), [p4-02](evidence/p4-02-plan-role-lab2-after-apply.txt)); PR #25: 7/7 checks green, `plan (lab2-dev)` 21 to add, account ID redacted ([p4-03](evidence/p4-03-pr-checks.png), [p4-04](evidence/p4-04-lab2-plan-comment.png), [p4-05](evidence/p4-05-pr25-checks-api.txt)); permission test 11/11 ([p4-06](evidence/p4-06-permission-test-table.png)), 12/12 after the Lab 2 state row was added in 4-G; `plan (lab2-dev)` made a **required check** in the `protect-main` ruleset (now 7 required checks) ([p4-13](evidence/p4-13-ruleset-7-required-checks.png), [p4-13b](evidence/p4-13b-ruleset-required-checks-api.txt)) |
| 4-F | First session: apply from the laptop, verify, destroy | Up for about 32 minutes; one apply error diagnosed and recovered (section 8); all checks below passed; 21 destroyed, 0 left ([p4-07](evidence/p4-07-apply-slr-race-and-recovery.txt) to [p4-12](evidence/p4-12-destroy-and-leftover-check.txt)) |

**Session 1 checks (2026-12-08, lab measurements):**

| Check | Result |
| --- | --- |
| Both targets healthy behind the load balancer | Yes: both healthy when first checked, about 3 minutes after launch (time to healthy not measured; Phase 5) |
| Traffic spread across both AZs | 8 requests: served by one server in us-east-2a and one in us-east-2b ([p4-08](evidence/p4-08-alb-targets-both-azs.txt), [p4-10](evidence/p4-10-web-page-browser.png)) |
| `/health` | 200 |
| Port 22 from the internet | Not reachable |
| Servers | No public IP, no key pair, IMDSv2 required, instance profile `olaolu-dev-web-instance` |
| Security groups | Load balancer: in 80 from anywhere, out 8080 to the servers only. Servers: in 8080 from the load balancer only; out 443 to the endpoints and S3 only. Endpoints: in 443 from the servers only. **0 rules allow port 22** in the VPC ([p4-09](evidence/p4-09-servers-sg-chain-ssm.txt)) |
| Session Manager | Both servers registered (agent 3.3.5828.0); login as `ssm-user` with no SSH, key or open port ([p4-11](evidence/p4-11-ssm-session-inside-server.txt)) |
| Inside a server | IMDSv1 refused (401); `webapp` and `auditd` active; **sshd listening on port 22** (finding, below) |
| Destroy | 21 destroyed in about 3 minutes; state, load balancers, groups, endpoints, instances, volumes, IPs, interfaces, security groups and the IAM role all 0 afterwards ([p4-12](evidence/p4-12-destroy-and-leftover-check.txt)) |

**Checkov skips (8), each recorded next to the resource:**

| Check | Why skipped in this lab | Production |
| --- | --- | --- |
| CKV_AWS_2, CKV_AWS_103, CKV2_AWS_20 | No domain, so no TLS certificate: HTTP only (known limitation) | HTTPS listener with an ACM certificate, TLS 1.2+, HTTP redirected |
| CKV_AWS_378 | Load balancer to server traffic stays inside the VPC on private subnets | TLS ends at the load balancer, or end-to-end TLS if required |
| CKV_AWS_260 | A public website must accept port 80 from everyone; only the load balancer is exposed | Port 443 |
| CKV_AWS_150 | Load balancer is destroyed after every session | Deletion protection on |
| CKV_AWS_91 | Access logs for 1–2 hour sessions add little; request logging is Lab 4 | Access logs to S3 |
| CKV2_AWS_28 | No real users; a web ACL has its own charge | AWS WAF managed rules |

**Known gaps (accepted, documented):**

- **Security-group drift blind spot.** Rules are separate resources (`aws_vpc_security_group_*_rule`), so a rule added by hand in the console is not detected by `terraform plan`. Accepted for the lab; Lab 1's default-SG fix (`ingress = []`) does not apply to this style. A periodic check or AWS Config rule would close it.
- **sshd listens on port 22 on running servers.** The image has sshd *disabled at boot* (checked in the Phase 3 build), yet it was running after launch: something started it on first boot. It is not reachable (no rule allows port 22, no public IP, no key pair, no authorized keys), but it is a defence-in-depth gap. **Resolved in Phase 5:** cause found (`cloud-init.service` has `Wants=sshd.service`) and sshd masked in image v2.
- **Interface endpoints in one AZ** (ADR-003): if us-east-2a fails, Session Manager stops working; the website keeps serving from 2b.

### Phase 5: load tests and failure drills

**Goal:** measure how the tier behaves under load and when things break: a server crashes, an Availability Zone is lost, load rises, a new image is released, and a **broken** image is released. Fix the sshd finding from Phase 4. Two billable sessions (A and B), each applied from the laptop and destroyed afterwards.

```
loadtest/
├── web.js        # k6: 10 virtual users, ramp/hold/ramp; thresholds: errors < 1%, p95 < 500 ms, checks > 99%;
│                 # counts which server answered each request (instance ID + AZ from the page)
└── servers.py    # reads k6's JSON output: requests and failures per server per 10 s (UTC)
terraform/
├── scaling.tf    # target tracking: group average CPU 50%; rollback alarm: an unhealthy target in 3 of 3 one-minute periods
└── compute.tf    # + detailed monitoring (1-minute metrics), warm-up 60 s, instance refresh: Rolling,
                  #   min 100% / max 200% healthy, auto rollback on the alarm, launch template version pinned
```

**How a release works here:** a new image changes the launch template, which gets a new **numbered version**; Terraform points the group at it and starts an **instance refresh**. With min 100% / max 200%, AWS launches the new servers **first**, waits until they are healthy plus 60 s of warm-up, then deregisters, drains (30 s) and terminates the old ones. If the rollback alarm fires during the refresh, AWS rolls back on its own. `terraform apply` only **starts** the refresh; progress was followed with `describe-instance-refreshes`.

| Part | What was done | Result |
| --- | --- | --- |
| 5-A | Design: drills, measurements, session plan, cost per session | Agreed before any code |
| 5-B | k6 installed from the release archive, checksum verified | k6 v2.4.0 ([p5-01](evidence/p5-01-k6-install.txt)) |
| 5-C | Terraform: scaling policy, rollback alarm, detailed monitoring, instance refresh with auto rollback (read from the AWS docs first: rollback needs a numbered launch template version, and an alarm already in ALARM or INSUFFICIENT_DATA blocks a refresh) | PR #26: 7/7 checks green ([p5-02](evidence/p5-02-pr26-checks-api.txt)) |
| 5-D | Session A: time to healthy, sshd cause, baseline load, drills 1–3, destroy | Below ([p5-03](evidence/p5-03-apply-time-to-healthy.txt) to [p5-09](evidence/p5-09-destroy-and-leftover-check.txt)) |
| 5-E | Fixes: sshd and its socket **masked** in the image; build checks that can actually fail; `cloud-init clean`; rollback alarm widened to 3 of 3 minutes; a `health_fault` build option for the drill image (named `olaolu-broken-web-*`, so the default lookup can never pick it); Terraform variable `image_name_pattern` | Image v2 `olaolu-web-20261209-130959` and the broken image built; 0 build resources left ([p5-10](evidence/p5-10-image-v2-build.txt), [p5-11](evidence/p5-11-broken-image-build.txt)) |
| 5-F | Session B: start on v1, release v2 under load, verify the sshd fix, release the broken image under load, fix forward, destroy | Below ([p5-12](evidence/p5-12-b1-apply-v1.txt) to [p5-16](evidence/p5-16-destroy-and-leftover-check.txt)); the broken image and its snapshot were deleted afterwards |

**sshd root cause (session A, read-only Run Command, [p5-04](evidence/p5-04-sshd-investigation.txt)):** `sshd.service` was disabled, but `/usr/lib/systemd/system/cloud-init.service` contains `Wants=sshd.service`, so cloud-init started sshd on every boot. *Disabled* only means "not started at boot by its own install links"; another unit can still pull it in. *Masked* means nothing can start it. Side finding: the image carried the build server's cloud-init log.

**Session A (2026-12-09, 11:23–12:46 UTC; k6 from the laptop, 10 virtual users; lab measurements):**

| Test | What was done | Requests (failed) | Result |
| --- | --- | --- | --- |
| Time to healthy | Fresh apply, target health logged every 5 s | – | 55–60 s from launch to healthy ([p5-03](evidence/p5-03-apply-time-to-healthy.txt)); 23–50 s for later launches |
| Baseline | 2 servers, steady load | 2,579 (0) | p95 55 ms, about 15 requests/s, split 50/50 across 2a and 2b ([p5-05](evidence/p5-05-baseline-load.txt)) |
| Drill 1: a server crashes | `terminate-instances` on the 2a server under load, without deregistering it first | 5,027 (**83 = 1.65%**) | Threshold **failed**: 60 × 502 and 23 × 5 s timeouts in the 23 s until the load balancer's health checks marked the server gone; the 2b server then carried all traffic with no slowdown. Auto Scaling replaced the server by itself: 2 healthy servers again **about 1 min 39 s** after the crash ([p5-06](evidence/p5-06-drill1-terminate-under-load.txt)) |
| Drill 2: lose an Availability Zone (simulated) | Group changed to the 2b private subnet only, under load | 5,237 (**0**) | Auto Scaling launched a replacement in 2b **first**, then deregistered and drained the 2a server; back to 2 healthy servers in about 1 minute ([p5-07](evidence/p5-07-drill2-lose-an-az.txt)) |
| Drill 3: scale-out | Synthetic CPU load (`yes > /dev/null` on both vCPUs, 8 minutes, through Run Command) plus k6 | 9,018 (**0**) | Group CPU about 99%; the policy raised the group from 2 to 4 servers **about 4 min 14 s** after the load started; new servers healthy in about 23 s; p95 65 ms ([p5-08](evidence/p5-08-drill3-scale-out.txt)) |
| Destroy | `plan -destroy -out` (23), apply, leftover check | – | 0 left, including CloudWatch alarms and scaling policies ([p5-09](evidence/p5-09-destroy-and-leftover-check.txt)) |

**Session B (2026-12-09, 21:29–22:30 UTC; lab measurements):**

| Step | What was done | Requests (failed) | Result |
| --- | --- | --- | --- |
| B1 | Apply with image v1 pinned (`-var image_name_pattern=olaolu-web-20261208-*`) | – | 23 added; healthy in about 27 s; rollback alarm OK before any release ([p5-12](evidence/p5-12-b1-apply-v1.txt)) |
| B2: release v2 | Apply with the default pattern (newest image = v2) under load | 10,806 (**0**) | Instance refresh **Successful** in about 3 min 21 s: 2 v2 servers launched first, v1 servers drained after the warm-up; p95 46 ms ([p5-13](evidence/p5-13-b2-release-v2.txt)) |
| B3: sshd fix | Read-only Run Command on both v2 servers | – | `sshd.service` and `sshd.socket` **masked** and inactive; the only TCP listener is the app on 8080, **nothing on port 22**; cloud-init log starts at the server's own boot ([p5-14](evidence/p5-14-b3-sshd-fix-verified.txt)) |
| B4: release a broken image | Apply with `-var image_name_pattern=olaolu-broken-web-*` (`/health` returns 500) under load | 12,992 (**0**) | The broken servers never became healthy, so they never received traffic; Auto Scaling replaced them twice with more broken servers; the alarm went to ALARM about 5 min after the release began and AWS **rolled back automatically**: `RollbackSuccessful` about 6 min 31 s after the refresh started ([p5-15](evidence/p5-15-b4-broken-release-rollback.txt)) |
| B4b: after the rollback | One v2 server terminated under load | 8,295 (96 = 1.15%, from the crash itself, as in drill 1) | **Every self-healing replacement launched from the broken image** (3 in a row): the rollback restored the servers but the group still pointed at the broken launch template version. The site ran on one server ([p5-15b](evidence/p5-15b-b4b-group-still-broken.txt)) |
| Fix forward | Reverted the code (default pattern) and applied | – | Launch template and group updated to v2, but AWS **refused the refresh**: the rollback alarm was still in ALARM. Self-healing replaced the broken server with a v2 server; healthy at 22:18:50, alarm OK at 22:20:06; `terraform plan`: No changes ([p5-15c](evidence/p5-15c-fix-forward-revert-code.txt)) |
| B5 | Destroy and leftover check | – | 23 destroyed; 0 left ([p5-16](evidence/p5-16-destroy-and-leftover-check.txt)) |

**What the drills show:**

- **Planned removals are invisible to users; unplanned ones are not.** When Auto Scaling removes a server itself (AZ rebalance, instance refresh), it deregisters and drains first: 0 errors in every such test. A crash gives about 20–30 s of errors until the load balancer's health checks notice (15 s × 2, decision 4A-2). Faster checks, client retries or more servers would shrink that window; it is a trade-off, not a bug.
- **Automatic rollback protects users, but it is not the end of the incident.** It restored the servers, not the group's configuration: Terraform had already moved the group to the broken version before starting the refresh, and the rollback kept it there. Until the code was reverted, every new server would have been broken. After any automatic rollback, revert the change in code at once, and expect the refresh to wait until the rollback alarm clears.

**Known gaps and open questions:**

- **AZ loss is simulated** by removing a subnet from the group; AWS doesn't let a customer fail a real AZ. The interface endpoints stay in 2a (ADR-003).
- **CI cannot plan Lab 2 while it is running.** The plan role reads only what the lookups need (Phase 4-E), not the live web-tier resources, so a pull request opened during a session would fail its `plan (lab2-dev)` check. Sessions are short and no pull request was opened during one. (Since Phase 7, CI no longer plans Lab 2 at all; see the Phase 7 section.)
- **Answered in Phase 7:** in drill 3, the group-average CPU stayed about 99% after the two idle servers joined because the group figure did not include them yet (Phase 7, part 7-C).

### Phase 7: wrap-up

**Goal:** leave nothing behind in AWS, answer the open question from Phase 5, write down how to handle a rollback, catch build mistakes before merge, and finish the documentation. One small AWS change (image deletion); no billable session.

| Part | What was done | Result |
| --- | --- | --- |
| 7-A | Plan agreed; Phase 6 (CloudWatch agent) deferred to Lab 4 | Branch `lab2-phase7-wrapup` |
| 7-B | Deregistered images v1 and v2 and deleted their snapshots; final leftover check | 0 in all 15 categories checked: images, snapshots, volumes, instances, load balancers, target groups, Auto Scaling groups, launch templates, alarms, scaling policies, endpoints, Elastic IPs, web-tier security groups, Packer security groups and key pairs ([p7-01](evidence/p7-01-lab2-final-leftover-check.txt)). Kept: the free Auto Scaling service-linked role |
| 7-C | The drill 3 CPU question, answered from CloudWatch's stored data (1-minute data is kept 15 days; read-only queries) | Below ([p7-02](evidence/p7-02-drill3-cpu-explained.txt)); a dated note added to [p5-08](evidence/p5-08-drill3-scale-out.txt) |
| 7-D | Runbook for the situation B4b proved: [after an automatic rollback](docs/runbooks/after-automatic-rollback.md) | What is true after `RollbackSuccessful`, what not to do, steps (revert in code, expect the refresh to be refused while the alarm is in ALARM), four checks |
| 7-E | New CI job `lab2-checks` in the pull-request workflow: app tests, ansible-lint (production profile), `packer fmt` and full `packer validate` for both image variants; pinned tool versions; Packer download checked against a SHA-256 from HashiCorp's signed checksum file; no AWS credentials | All steps run locally first; full `packer validate` works without credentials and fails on the Phase 5 `tostring()` mistake; Checkov on the workflow 112 passed, 0 failed. **On PR #27:** green on its first run (about 35 s); made a required check; a deliberate ansible-lint error (`copy` instead of `ansible.builtin.copy`) turned it **red at the ansible-lint step and blocked the merge**; the revert turned it green ([p7-04](evidence/p7-04-lab2-checks-failed-merge-blocked.png), [p7-04b](evidence/p7-04b-lab2-checks-lint-log.png), [p7-05](evidence/p7-05-lab2-checks-green.png)) |
| 7-F | `plan (lab2-dev)` failed on the Phase 7 pull request: `Your query returned no results` from `data.aws_ami.web` | Caused by 7-B: with every `olaolu-web-*` image deleted, the image lookup has nothing to find, so the plan can only fail. Lab 2 removed from the CI plan matrix; in the `protect-main` ruleset `plan (lab2-dev)` replaced by `lab2-checks` as a required check (still 7) ([p7-03](evidence/p7-03-ruleset-lab2-checks-required.png)). Lab 2 code stays checked on every pull request by `fmt-validate` (validate, no AWS) and `lab2-checks`. A future Lab 2 session starts with a Packer build |
| 7-G | Least privilege after 7-F: removed the plan role's now-unused Lab 2 permissions (image lookups, Lab 2 state and lock) with a laptop apply in `ci-identity`; the permission test's Lab 2 rows changed from *allow* to *deny* | Plan 0/1/0 (removals only); re-plan No changes; policy simulator: Lab 2 actions `implicitDeny`, dev/prod state and network reads still allowed ([p7-06](evidence/p7-06-plan-role-lab2-removed.txt)); PR #28 permission test 12/12 with the Lab 2 rows denied ([p7-07](evidence/p7-07-permission-test-lab2-denied.png)) |

**Drill 3 CPU question (7-C).** The group's CPU figure is an average over the servers that *count*, and new servers are left out until their warm-up ends (AWS: "Until its specified warmup time has expired, an instance is not counted toward the aggregated EC2 instance metrics of the Auto Scaling group"). The figure's `SampleCount` showed **2 servers** until 12:35 UTC, while the two new servers' own CPU was about 0.6%; a true four-server average would have been about 50%. Open: they counted from about 6.5 minutes after launch, longer than the 60 s warm-up predicts. Lesson: during a scale-out, check `SampleCount` or per-server CPU before reading the group average.

**Why the CI job runs on every pull request:** a required check skipped by a path filter never reports, so pull requests that don't touch Lab 2 could never merge. It takes about a minute.

## 7. Testing and validation

| Test | Phase | Result |
| --- | --- | --- |
| App tests (`tests/test_app.py`): health 200, fault switch 500, page, 404, clean stop | 2 | 5/5 pass ([p2-02](evidence/p2-02-app-tests-and-lint.txt)) |
| `ansible-playbook --syntax-check`; `ansible-lint` production profile | 2 | OK; 0 failures, 0 warnings, 14 files ([p2-02](evidence/p2-02-app-tests-and-lint.txt)) |
| Playbook against Amazon Linux 2023 container, run twice | 2 | 12/12 checks; second run `changed=0` ([p2-01](evidence/p2-01-container-test.txt)) |
| Session Manager plugin signature and fingerprint | 3 | Good signature, fingerprint matches AWS's published value ([p3-01](evidence/p3-01-session-manager-plugin.txt)) |
| `packer validate -evaluate-datasources` (real AWS lookups) | 3 | Valid ([p3-02](evidence/p3-02-packer-init-validate.txt)) |
| Image build: playbook on a real AL2023 server, then service, audit, SSH, kernel and IMDS checks | 3 | All passed; no temporary resources left ([p3-03](evidence/p3-03-packer-build-log.txt), [p3-04](evidence/p3-04-build-cleanup-and-ami.txt)) |
| Checkov (Terraform + workflows, whole repo) | 4 | 0 failed, 8 skipped with reasons (CI, PR #25) |
| Plan role: validate-policy and policy simulator after adding Lab 2 reads | 4 | 0 findings; 18/18 as expected ([p4-01](evidence/p4-01-plan-role-lab2-before-apply.txt)) |
| CI plan of Lab 2 with the plan role; permission test | 4 | 21 to add, no access errors; 11/11 rows ([p4-04](evidence/p4-04-lab2-plan-comment.png), [p4-06](evidence/p4-06-permission-test-table.png)) |
| Session 1: health, both AZs, no SSH, IMDSv2, security-group chain, Session Manager | 4 | All passed; finding: sshd running (Phase 4 known gaps) ([p4-08](evidence/p4-08-alb-targets-both-azs.txt) to [p4-11](evidence/p4-11-ssm-session-inside-server.txt)) |
| k6 baseline and drills 1–3 under load (session A) | 5 | Baseline and drills 2–3: 0 failed; drill 1 (crash): 1.65% failed, threshold failed as expected; self-healing in about 1 min 39 s ([p5-05](evidence/p5-05-baseline-load.txt) to [p5-08](evidence/p5-08-drill3-scale-out.txt)) |
| Image build v2 and broken image: `/health` 200 or 500 as expected, sshd and its socket masked; full `packer validate` for both variants | 5 | Passed; 0 build resources left ([p5-10](evidence/p5-10-image-v2-build.txt), [p5-11](evidence/p5-11-broken-image-build.txt)) |
| Release v2 and broken release under load (session B) | 5 | 0 failed in both; refresh Successful; broken release rolled back automatically ([p5-13](evidence/p5-13-b2-release-v2.txt), [p5-15](evidence/p5-15-b4-broken-release-rollback.txt)) |
| sshd fix on running servers | 5 | Masked, inactive, nothing on port 22 ([p5-14](evidence/p5-14-b3-sshd-fix-verified.txt)) |
| Final leftover check after deleting both images | 7 | 0 in all 15 categories ([p7-01](evidence/p7-01-lab2-final-leftover-check.txt)) |
| `lab2-checks` CI job steps, run locally; full `packer validate` without AWS credentials, including a negative test (`tostring()` put back in a scratch copy) | 7 | All pass; the negative test fails with `There is no function named "tostring"` as intended |
| Failure test in CI: a deliberate ansible-lint error pushed to PR #27, then reverted | 7 | `lab2-checks` red at the ansible-lint step (`fqcn[action-core]`), merge blocked; green after the revert, 7/7 required checks ([p7-04](evidence/p7-04-lab2-checks-failed-merge-blocked.png), [p7-04b](evidence/p7-04b-lab2-checks-lint-log.png), [p7-05](evidence/p7-05-lab2-checks-green.png)) |

Not done: a baseline against a single server without the load balancer (planned in Phase 1); the drills above measured the group directly.

## 8. Failure and recovery

Drills run in Phase 5 (details and evidence in the Phase 5 section):

| Failure | Detected by | Recovery | Users saw (lab measurement) |
| --- | --- | --- | --- |
| A server crashes | Load balancer health checks (about 25 s), then the EC2 status in Auto Scaling | Replacement launched automatically; 2 healthy servers after about 1 min 39 s | 1.65% errors for about 23 s |
| An Availability Zone becomes unusable (simulated) | Auto Scaling (subnet no longer in the group) | Replacement in the other AZ launched first, then the old server drained | 0 errors |
| Load rises | Target tracking on average CPU (1-minute metrics) | 2 → 4 servers in about 4 min | 0 errors |
| A broken image is released | `/health` fails, rollback alarm (3 of 3 minutes) | Instance refresh rolled back automatically in about 6.5 min; then the code was reverted | 0 errors during the release |

Not drilled: an instance missing from Session Manager and a scaling policy that never fires.

### Problems hit during the build

| Phase | Symptom | Cause | Fix |
| --- | --- | --- | --- |
| 2 | `ansible-lint`: `syntax-check[unknown-module]: couldn't resolve module/action 'ansible.posix.sysctl'` | ansible-lint runs in its own pipx environment and can't see collections installed with Ansible | Declare the collection in `requirements.yml` (version range pinned); ansible-lint installs it from there, and the dependency is documented |
| 2 | A local commit held 232 files instead of 14; the staged scan flagged email addresses | ansible-lint had downloaded the collection **into the repository folder** (`.ansible/`), and Python wrote a `__pycache__`; the scan and the commit ran in one chained command, so the commit happened anyway | Caught before any push. `.ansible/`, `__pycache__/` and `*.pyc` added to `.gitignore`, files removed from the index, commit amended to the 14 intended files. Lesson: run the scan as its own step and read the hits and the file count before committing |
| 2 | Container test, first run: `[Errno 2] No such file or directory: '/etc/sysctl.d/.ansible_m_sysctl_….conf'` | The minimal container image has no `/etc/sysctl.d`; a real server does | The roles now create `/etc/sysctl.d`, `/etc/modprobe.d`, `/etc/security/limits.d` and `/etc/systemd/system` if missing (no change on a real server) |
| 3 | `gpg --verify`: the expected line `Good signature from "AWS Systems Manager Session Manager"` seemed missing | The key's real name is "AWS SSM Session Manager"; the expected text came from AWS's example | The pass rule is "Good signature" **plus** the fingerprint AWS publishes; a name is only a label anyone can copy |
| 3 | `packer validate` passed, but `packer validate -evaluate-datasources` failed: `No valid credential sources found` | Plain `validate` skips the AWS lookups. Packer's AWS library can't read the session format that `aws login` stores; the AWS CLI can | Run Packer after `eval "$(aws configure export-credentials --format env)"`: the same short-lived credentials passed as environment variables in that shell only (nothing written to disk, no long-lived keys). Lesson: validate with the real lookups before trusting "valid" |
| 3 | Design note said Packer's temporary security group "must be restricted either way" | Packer's default source is `0.0.0.0/0`, but that applies only when Packer adds an SSH rule | Read the plugin source: with the Session Manager tunnel no ingress rule is created at all. Claim corrected; no restriction setting needed |
| 4 | CI plan would fail on Lab 2 lookups (found before the first CI run) | `olaolu-gha-plan` only had Lab 1's read actions and state keys | Ran the plan locally, listed the API calls Terraform made from CloudTrail, added exactly the missing ones: `ec2:DescribeImages`, `ec2:GetInstanceUefiData` (the provider calls it with the image ID) in us-east-2, the Lab 2 state object and its lock file. CI plan then ran with no access errors |
| 4 | First apply: `waiting for Auto Scaling Group capacity satisfied: ... Access denied when attempting to assume role ... AWSServiceRoleForAutoScaling` | This was the account's first Auto Scaling group, so AWS created the Auto Scaling service-linked role during the apply (22:10:20 UTC); the first launch attempts (22:10:25) ran before the new role had propagated through IAM (eventual consistency). Auto Scaling retried by itself and launched both servers at 22:11:30; Terraform had already marked the group *tainted* | Checked the scaling activities and target health first: both targets healthy. Only then `terraform untaint aws_autoscaling_group.web` (state only, nothing changed in AWS); re-plan: No changes ([p4-07](evidence/p4-07-apply-slr-race-and-recovery.txt)). Lesson: untaint only after proving the real resource is healthy; otherwise let Terraform replace it. Happens once per account |
| 4 | A long command pasted into a Session Manager shell ran only partly | The terminal split the pasted line | Type or paste one short command at a time; the IMDSv2 token check is covered by the app itself, which reads its instance ID through IMDSv2 |
| 5 | sshd was running on new servers although the image had it disabled | `cloud-init.service` has `Wants=sshd.service`; "disabled" does not stop another unit from starting a service | Mask `sshd.service` and `sshd.socket` in the image (masking does not stop the running sshd, so the build connection survives); verified on running v2 servers |
| After 7 (2026-12-29) | `lab2-checks` went red on a Lab 3 pull request with no Lab 2 change: `ansible-galaxy` got `HTTP Code: 503` | Ansible Galaxy, where `ansible.posix` was downloaded from, was down for over a day; the required check depended on it at run time, and the version was a range (`>=2.2.0,<3.0.0`), not a pin | `requirements.yml` installs `ansible.posix` 2.2.2 from its GitHub repository at the exact release commit (the project publishes no release files, so no file checksum is possible; Git checks the commit ID, SHA-1). Tested: lint passes with Galaxy down; a wrong commit ID stops the install. Same file for CI, the laptop and the Packer build |
| 5 | The Phase 3 build check for sshd could never have failed | It was written `test … && echo`: under `set -e`, a failing command before `&&` does not stop the script | Every build check now ends in `\|\| exit 1`. Lesson: make a test fail once on purpose before trusting it |
| 5 | `packer build` failed in 3 s: `There is no function named "tostring"` | Packer's HCL has fewer functions than Terraform's; `packer validate -syntax-only` does not check function calls | Replaced with a conditional; the full `packer validate` (both variants) is now run before every build |
| 5 | Evidence copy put 10 Lab 1 files into the Lab 2 evidence folder | The pattern `p5-*` also matched Lab 1's Phase 5 files, which use the same prefix | Removed before staging; Lab 2 evidence is now copied by exact file name |
| 5 | k6 per-server table labelled local time as UTC | `servers.py` used the timestamp's own offset | Times converted to UTC before grouping |
| 5 | After an automatic rollback, self-healing launched broken servers | Terraform moved the group to the new launch template version before starting the refresh; the rollback restored the servers but left the group on the broken version | Revert the change in code and apply. The refresh was refused while the alarm was in ALARM; self-healing then launched v2 servers from the corrected group |
| 7 | `plan (lab2-dev)` failed on every pull request after the images were deleted: `Your query returned no results` (`data.aws_ami.web`) | Deleting the images (7-B) removed what the Lab 2 lookup finds; the side effect on CI was not checked before the deletion | Lab 2 taken out of the CI plan; `lab2-checks` made required instead. Lesson: before deleting something, search the code and pipelines for what looks it up |
| 7 | `gpg --verify` of Packer's checksum file: `Can't check signature: No public key` | The keyring from the HashiCorp apt setup holds the apt repository key, not the release-signing key | Imported HashiCorp's published key into a throwaway keyring and compared its fingerprint (`C874 011F … 72D7 468F`); the signature was made by its signing subkey: good. Lesson: a missing key is not a bad signature, but don't skip the check |
| 3 | Harmless warnings in the build log: Python 3.9 interpreter discovery, `sftp`/`scp` transfer fallback, a `cryptography` deprecation | Ansible defaults on AL2023 (system Python 3.9) and over the tunnel | No action; noted so they aren't mistaken for failures. Pinning `ansible_python_interpreter` is a possible later clean-up |

## 9. Security considerations

Proven in session 1 (Phase 4): servers in private subnets with no public IP, no key pair and no rule for port 22; admin access only through Session Manager (IAM-controlled, logged in CloudTrail); IMDSv2 required; security groups chained by reference (internet → load balancer → servers → endpoints); encrypted volumes; an instance role limited to the SSM Agent's actions; CI can plan Lab 2 but never apply it. Phase 5 closed the sshd gap: sshd and its socket are masked in the image, and nothing listens on port 22 on running servers. **Known limitations:** the load balancer serves plain HTTP, because a TLS certificate needs a domain this lab does not buy; Session Manager depends on endpoints in one AZ (ADR-003).

## 10. Controls and compliance

Lab controls mapped to NIST SP 800-53 Rev. 5 and CIS (by title; item numbers pinned to a named benchmark version later). Full rows with evidence: [control matrix, Lab 2](../../docs/compliance/control-matrix.md#lab-2-highly-available-self-healing-web-tier).

| # | Control | NIST | Phase |
| --- | --- | --- | --- |
| 2.01 | One reviewed, versioned image for every server | CM-2 | 3 |
| 2.02 | Hardened OS settings baked into the image | CM-6 | 2, 3 |
| 2.03 | Only what the web server needs runs (SSH server masked, unused modules blocked, sandboxed app); Phase 4 sshd gap closed in Phase 5 | CM-7 | 2, 3, 4, 5 |
| 2.04 | Audit daemon installed, enabled, running | AU-12 | 2, 3 |
| 2.05 | OS patched in the image; servers replaced, not patched | SI-2 | 3 |
| 2.06 | IMDSv2 required | AC-3 | 3, 4 |
| 2.07 | Image snapshot and server volumes encrypted | SC-28 | 3, 4 |
| 2.08 | No inbound port for remote access, even during builds | AC-17 | 3 |
| 2.09 | Tools verified by signature before install | SI-7 | 3 |
| 2.10 | Configuration tested locally, then re-checked on a real server; build checks that can actually fail; the same checks on every pull request | SA-11 | 2, 3, 5, 7 |
| 2.11 | Servers unreachable from the internet; load balancer is the only way in | SC-7 | 4 |
| 2.12 | Each tier accepts only the tier in front of it (security groups chained by reference) | SC-7(5) | 4 |
| 2.13 | Admin access to running servers only through Session Manager | AC-17 | 4 |
| 2.14 | Instance role and CI plan role limited to what they use | AC-6 | 4 |
| 2.15 | A failed server or a lost AZ is recovered without human action | CP-10 | 5 |
| 2.16 | Recovery tested under load, measured and documented | CP-4 | 5 |
| 2.17 | Releases are controlled; a bad release rolls back automatically | CM-3, CM-3(2) | 5 |
| 2.18 | Capacity grows with load within set limits (looser fit) | SC-6 | 5 |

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
**Phase 5 additions** (Price List API, us-east-2, 2026-12-09): detailed monitoring publishes about 7 metrics per server at $0.30 per metric-month (about $0.003 per hour per server); CloudWatch alarms are $0.10 per alarm-month (the rollback alarm plus the two the scaling policy creates), charged only while they exist. Drills briefly ran up to 4 servers, and every launched server bills at least 60 seconds.
**Actual spend:** recorded per session in [the cost log](../../docs/cost-log.md): within the Free plan credit (Cost Explorer checked 2026-12-10). Every session's resources were destroyed and checked; the last stored items (images v1 and v2, about $0.40 per month each) were deleted on 2026-12-10, so the lab costs nothing while idle.

## 12. Cleanup

**Every session:** `terraform plan -destroy -out`, apply, then a read-only check that nothing is left (state, load balancers, groups, launch templates, endpoints, instances, volumes, IPs, security groups, alarms, scaling policies). **End of the lab:** deregister every image and delete its snapshot.

**Phase 3 build (2026-12-08):** Packer deleted its build server and every temporary resource; a read-only check found none left ([p3-04](evidence/p3-04-build-cleanup-and-ami.txt)). The AMI `olaolu-web-20261208-094830` and its snapshot are kept on purpose for Phase 4.

**Phase 4 session 1 (2026-12-08):** `terraform plan -destroy -out` (21 to destroy), then apply; done in about 3 minutes (interface endpoints are the slowest). Check afterwards: state empty; 0 load balancers, target groups, Auto Scaling groups, launch templates, endpoints, instances, volumes, Elastic IPs, network interfaces in the dev VPC, `olaolu-dev-web*` security groups; IAM role and profile gone ([p4-12](evidence/p4-12-destroy-and-leftover-check.txt)). Kept: the AMI and snapshot (Phase 5) and the AWS-managed Auto Scaling service-linked role (free).

**Phase 5 sessions A and B (2026-12-09):** the same destroy and check after each session; both found 0 left, now also checking CloudWatch alarms and scaling policies ([p5-09](evidence/p5-09-destroy-and-leftover-check.txt), [p5-16](evidence/p5-16-destroy-and-leftover-check.txt)). Packer removed its build resources after both image builds. The broken drill image and its snapshot were deleted the same day; images v1 and v2 are kept until Phase 7.

**Phase 7 (2026-12-10):** images v1 and v2 deregistered and both snapshots deleted; final check found 0 left in all 15 categories ([p7-01](evidence/p7-01-lab2-final-leftover-check.txt)). Nothing from Lab 2 remains in AWS except the free Auto Scaling service-linked role, which AWS manages.

## 13. Results: before and after

| | Before: one hand-configured server | After: this lab (lab measurements) |
| --- | --- | --- |
| A server fails | Site down until someone notices and rebuilds it | Replaced automatically in about 1 min 39 s; 1.65% of requests failed for about 23 s |
| An Availability Zone is lost | Site down | Simulated: rebuilt in the other AZ with 0 failed requests |
| Traffic rises | Nowhere to go | 2 → 4 servers automatically (target tracking, CPU 50%), 0 failed requests |
| Releasing a new version | Hand changes on a live server | New image through code and a pull request, rolled out under load with 0 failed requests |
| A bad release | Users find it | Stopped by health checks and rolled back automatically, 0 failed requests; runbook for what comes next |
| Rebuilding a server | Rarely identical | Every server from one versioned, tagged image; the build fails if any check fails |
| Remote access | SSH open to the internet | No SSH (masked), no public IP, no key; Session Manager only, logged in CloudTrail |
| Build mistakes | Found when a build or release fails | Caught on the pull request by `lab2-checks` |
| Cost | Server runs all the time | About $0.11 per hour, only during sessions; no NAT gateway; nothing left after the lab |

## 14. Lessons learned

- **Measure, don't assume.** The design said "self-healing"; the drills showed what users actually see: nothing for planned removals, about 23 s of errors for a crash. Both are now numbers, with the trade-off (health-check speed) named.
- **An automatic rollback is the start of the fix, not the end.** It restored the servers but left the group on the broken version (B4b). The fix is a code change; the [runbook](docs/runbooks/after-automatic-rollback.md) writes this down.
- **A check you have never seen fail may not be able to fail.** One Phase 3 build check could never fail (`set -e` with `&&`); the broken image proved the release safeguards by failing on purpose.
- **"Disabled" is not "off".** sshd was disabled but another unit (`cloud-init`) started it; masking is the setting that means it. Found only by looking at a running server, not the build.
- **Read the documentation and the source before claiming behaviour.** Packer's tunnel creates no inbound rule (plugin source); a refresh refuses to start while its alarm is in ALARM (AWS docs, then seen in the fix forward); new servers don't count in the group's CPU while warming up (p7-02).
- **Validate the way the real run will.** `packer validate -syntax-only` passed a template the build rejected; full validation now runs on every pull request.
- **Cost control is a habit, not a setting.** Every session ended with destroy plus a leftover check; the last images were deleted at wrap-up.

## 15. Next

**Portfolio:** Lab 6 (FinOps: cost guardrails and a cost janitor) is next on this account, with Labs 3 and 4 on the local track (see the [portfolio README](../../README.md)).

**Improvements this lab would need before real use** (not built; listed honestly):

- HTTPS with a certificate (needs a domain); HTTP redirected.
- Interface endpoints in both AZs (ADR-003), so Session Manager survives the loss of 2a.
- A check for security-group rules added outside Terraform (the drift blind spot from Phase 4).
- CIS item numbers pinned to a named benchmark version (planned for Lab 5).
- Server logs and memory/disk metrics through the CloudWatch agent or Lab 4's stack (the deferred Phase 6).
- A rollback alarm on the load balancer's 5xx rate as well as unhealthy targets; client retries or more servers to shrink the crash window.
- `ansible_python_interpreter` pinned to remove the interpreter-discovery warning.
