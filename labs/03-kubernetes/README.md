# Lab 3: Kubernetes Platform: Resource Limits, Autoscaling and GitOps

> **Status: Phase 1 (design) complete (2026-12-18); Phase 2 (tools and cluster as code) next.** Nothing is built yet; sections below marked *planned* describe the agreed design and are rewritten as each phase is built and tested.
> Local lab cluster (kind) on a laptop; lab measurements only; not a production system.

## 1. Summary

- **Problem:** in a shared Kubernetes cluster, one workload without resource limits can use up a node's memory and get other teams' pods evicted; people with broad cluster access change things by hand, so the cluster drifts from Git and a bad release has no clean, fast rollback.
- **What this lab builds (planned):** a local Kubernetes platform (kind) where every team namespace has quotas, default limits, default-deny network rules and Pod Security `restricted`; a policy engine (Kyverno) rejects unsafe manifests; people get least-privilege access (Kubernetes RBAC) and only Argo CD changes the cluster, from Git; the Lab 2 app runs as a scanned, non-root container that scales on load.
- **Results:** *planned, filled in from lab measurements as each phase is tested.*

## 2. Why this lab: the problem and the evidence

**Job-market evidence.** In my analysis of 2,385 US cloud job postings (HiringCafe, November 2026), **Kubernetes** appeared in 29% of postings, **Docker** in 16% and **CI/CD** in 11%. Kubernetes is the most-requested skill this portfolio did not yet show. See the [portfolio README](../../README.md#how-these-labs-were-chosen) for the method.

**The production problem these skills solve.** In a shared cluster, one workload without resource limits (for example a batch job with a memory leak) uses up a node's memory, and Kubernetes evicts other teams' pods, including customer-facing ones. Engineers with broad cluster access make changes by hand with `kubectl`, so the cluster drifts from Git and a bad release has no clean, fast rollback.

Requirements:
1. A runaway workload in one team's namespace cannot take resources from another team's workloads.
2. The app scales out under load and back in afterwards, without manual steps.
3. Unsafe manifests (no limits, privileged or root containers, `:latest` tags, images from unknown registries) are rejected before they run, and the rejection rules are themselves tested in CI.
4. People have least-privilege access; Git, through Argo CD, is the only routine way to change the cluster, and a rollback is a `git revert`.
5. Container images are built and scanned by CI; nothing with known serious, fixable vulnerabilities is deployed.

## 3. Architecture

*Planned design (2026-12-18); redrawn "as built" when the lab is complete.*

```mermaid
flowchart TB
    subgraph gh["GitHub (no cluster credentials)"]
        pr[Pull request checks<br/>image build + Trivy scan,<br/>Helm lint, manifest validation,<br/>Kyverno policy tests]
        repo[(Repository<br/>charts, platform, gitops)]
        ghcr[(GitHub Container Registry<br/>image tagged by commit)]
        pr -->|on merge| ghcr
    end

    subgraph laptop["Laptop: Docker Desktop + kind (rebuilt from code each session)"]
        subgraph cluster["kind cluster: 1 control plane, 2 workers"]
            argo[Argo CD<br/>only writer]
            kyv[Kyverno<br/>admission policies]
            subgraph web["team-web namespace<br/>quota, limits, default-deny, PSA restricted"]
                app[Lab 2 app<br/>Deployment + HPA]
            end
            subgraph batch["team-batch namespace<br/>quota, limits, default-deny, PSA restricted"]
                leak[Leaking test job]
            end
            subgraph lt["load-test namespace"]
                k6[k6 Job]
            end
        end
        olu([Olu: read-only certificate;<br/>admin kubeconfig = break-glass])
    end

    argo -->|pulls| repo
    app -->|pulls image| ghcr
    k6 --> app
    kyv -.->|rejects unsafe pods| web
    kyv -.->|rejects unsafe pods| batch
    olu -.->|view only| cluster
```

## 4. Design decisions

| # | Decision | Choice | Why |
| --- | --- | --- | --- |
| A-1 | Managed Kubernetes | Local kind cluster; a short EKS session is a planned final phase, decided go/no-go then | $0 for the main lab; a long-running EKS cluster is excluded by the cost rules |
| A-2 | App | The Lab 2 Python app, in a container | Direct comparison of virtual machines (Lab 2) and containers (Lab 3) |
| B-1 | Code location | New folder `labs/03-kubernetes/` (`cluster/`, `app/`, `charts/web/`, `platform/`, `gitops/`, `tests/`, `docs/`); the Dockerfile builds Lab 2's `app.py` instead of copying it | One copy of the app, no drift |
| B-3 | Cluster lifecycle | Rebuilt from code every session, deleted at the end; node image pinned by digest | Proves the platform can be recreated from Git; frees laptop memory. See [ADR-001](docs/adr/ADR-001-rebuild-cluster-each-session.md) |
| B-5 | Bootstrap and GitOps | Only Argo CD is installed by hand; Argo CD installs everything else from `gitops/`, pulling from the public repository, with self-heal and prune | Git is the source of truth; GitHub never holds cluster credentials. See [ADR-002](docs/adr/ADR-002-argocd-bootstrap-gitops.md) |
| B-6 | Teams | Namespaces `team-web`, `team-batch`, `load-test`, each with a ResourceQuota, LimitRange, default-deny NetworkPolicies and Pod Security `restricted` | Makes isolation between teams testable |
| B-7 | Load testing | k6 runs as a Job inside the cluster; no ingress controller | `kubectl port-forward` sends all traffic to one pod; ingress-nginx was retired in March 2026 |
| B-8 | People's access | Kubernetes RBAC: a read-only client certificate for daily use, team groups read-only in their own namespace, Argo CD the only writer; the admin kubeconfig is break-glass (accepted risk) | Least privilege; makes "Git is the only way to change the cluster" true. See [ADR-003](docs/adr/ADR-003-rbac-break-glass.md) |
| B-9 | Admission rules | Pod Security `restricted` for pod security; Kyverno only for what it cannot do (explicit limits, no `:latest`, only this repository's registry); LimitRange as the in-cluster safety net | No duplicated rules; each tool does what it is best at. See [ADR-004](docs/adr/ADR-004-pod-security-kyverno-limitrange.md) |
| B-10 | Images and deploys | PR: build + Trivy scan + policy and chart tests (required); merge: push to GitHub Container Registry tagged by commit; a deploy is a normal PR changing the image digest | A reviewed, revertible deploy that never bypasses branch protection. See [ADR-005](docs/adr/ADR-005-image-flow.md) |
| C-3 | Scanner install | Trivy binary pinned and verified; not the `trivy-action` or `setup-trivy` actions | Those actions' version tags were force-pushed to malicious code in March 2026 (CVE-2026-33634) |

## 5. Prerequisites

*Planned; versions pinned when installed (Phase 2 onward).*

- Lab 1 complete (repository, branch protection, required checks); Lab 2's app (`labs/02-web-tier/ansible/roles/webapp/files/app.py`).
- Workstation: WSL 2 (Ubuntu 24.04), Docker Desktop with WSL integration, kind (v0.33.0 or later), kubectl, Helm; Kubernetes 1.36 node image pinned by digest. Measured memory budget recorded in Phase 2.
- No AWS resources and no AWS credentials, except in the optional EKS phase.

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design: scope, decisions, fact checks, README skeleton, ADRs | Complete (2026-12-18) |
| 2 | Tools and cluster as code; memory measured; NetworkPolicy enforcement test | Planned |
| 3 | Container and image CI: Dockerfile, leaking test job, Trivy, registry | Planned |
| 4 | Helm chart and team guardrails (quotas, limits, network rules, Pod Security) | Planned |
| 5 | GitOps with Argo CD and policy as code with Kyverno, tested in CI | Planned |
| 6 | RBAC and the main drills (memory leak, `git revert` rollback, denied manual change, load test) | Planned |
| 7 | Stretch, optional: disruption budget and node drain, further failure drills, image signing | Planned |
| 8 | EKS session, after a go/no-go check (laptop apply, destroyed the same day) | Planned |
| 9 | Wrap-up: README, controls, career outputs | Planned |

### Phase 1: design

**Goal:** settle scope, decisions and the facts they depend on before installing anything.

| Part | What was done | Result |
| --- | --- | --- |
| 1-A | Scope reviewed against the roadmap, Labs 1, 2 and 6 and this laptop; decisions agreed in four steps: scope (A-1 to A-7), design (B-1 to B-12), fact checks (C-1 to C-4), phase plan; README skeleton | Must-have scope and stretch separated; RBAC and CI policy tests added as must-haves; EKS kept as a final phase with a go/no-go check; laptop has room for a 3-node cluster (WSL 2: 15 GiB memory, 16 CPUs); no Kubernetes tools installed yet |
| 1-B | Five ADRs written: [cluster rebuilt each session](docs/adr/ADR-001-rebuild-cluster-each-session.md), [Argo CD bootstrap and GitOps](docs/adr/ADR-002-argocd-bootstrap-gitops.md), [RBAC with break-glass admin](docs/adr/ADR-003-rbac-break-glass.md), [Pod Security, Kyverno and LimitRange](docs/adr/ADR-004-pod-security-kyverno-limitrange.md), [image flow](docs/adr/ADR-005-image-flow.md) | Each records context, decision, consequences and rejected alternatives; one accepted risk recorded with an owner and end date (admin kubeconfig, ADR-003) |
| 1-C | Phase 1 write-up, portfolio README row, knowledge check | Pull request with the design only (no code, no cluster, no AWS change) |

**Facts checked before deciding (2026-12-18, official documentation and release pages):**

| Fact | Effect on the design |
| --- | --- |
| kind v0.33.0 ships node images for Kubernetes 1.37 (default), 1.36, 1.35 and 1.34, and asks for images to be pinned by digest | Use a 1.36 node image pinned `@sha256`, if Kyverno 1.20 supports 1.36 (checked at install) (C-4) |
| kind's documentation does not confirm that its default network plugin (kindnet) enforces NetworkPolicy | Prove enforcement with a deny test in Phase 2; Calico is the fallback (C-1) |
| The Trivy GitHub actions' version tags were force-pushed to malicious code in March 2026 (CVE-2026-33634) | Install the Trivy binary pinned and checksum-verified; no Trivy actions (C-3) |
| A new GitHub Container Registry package is private; making it public cannot be undone | Make it public after the first push, with explicit approval, so kind can pull without a token (C-2) |
| The LimitRange admission step changes pods before validating webhooks such as Kyverno run | Kyverno also checks the original manifests in CI, where no LimitRange has filled in limits (ADR-004) |
| Client certificates for people are issued through the Kubernetes CSR API (`kubernetes.io/kube-apiserver-client` signer, minimum lifetime 600 seconds, never approved automatically) | Daily read-only access by certificate; how the certificate's organisation field maps to groups is confirmed in Phase 6 (ADR-003) |
| ingress-nginx was retired in March 2026 | No ingress controller; k6 runs inside the cluster (B-7) |
| EKS: $0.10 per hour in standard support, $0.60 per hour in extended support; standard support covers 1.37, 1.36 and 1.35 | EKS only as a short, priced final session (A-1) |

**Problems found while designing (fixed before any code):** port-forward sends all load-test traffic to one pod, so the autoscaling test would be wrong (k6 moved into the cluster); a pull request opened by the CI token does not trigger required checks (deploys are normal PRs instead); without RBAC, "Git is the only way to change the cluster" would not be true (RBAC added).

## 7. Testing and validation

*Planned:* app unit tests (including Lab 2's); image scan; Helm lint and manifest validation; Kyverno policy tests with good and bad manifests (100% of bad ones rejected); a NetworkPolicy deny test; an RBAC `kubectl auth can-i` matrix; a k6 load test (2 pods to the autoscaler maximum and back); a full rebuild of the cluster from Git, timed.

## 8. Failure and recovery

*Planned drills:* a leaking batch job is OOMKilled and contained while the app's error rate is measured; a bad release is rolled back with `git revert` (time to healthy measured); a manual change is denied by RBAC, and one made with break-glass access is reverted by Argo CD.

## 9. Security considerations

*Planned:* non-root containers with no privilege escalation, all Linux capabilities dropped and a seccomp profile; default-deny network traffic; scanned images from one registry only; tools and CI actions pinned and verified; no secrets in Git; Argo CD reached only by port-forward; no cluster credentials in GitHub (Argo CD pulls). Known lab-only exception: metrics-server runs with `--kubelet-insecure-tls` on kind.

## 10. Controls and compliance

*Planned mapping, IDs to be checked against the NIST SP 800-53 Rev. 5 OSCAL catalogue before rows are added:* CM-6, CM-7, AC-6, SC-7, RA-5, SA-11, SC-6, CP-10; CIS Kubernetes Benchmark (version pinned when used) and NIST SP 800-190 (Application Container Security Guide). Implements controls aligned to these frameworks; not a compliance claim.

## 11. Cost by design

- **Main lab: $0.** Everything runs on the laptop; no AWS resources.
- **Avoided:** a long-running EKS cluster ($0.10 per hour in standard support, $0.60 per hour in extended support; [AWS EKS pricing](https://aws.amazon.com/eks/pricing/), checked 2026-12-18), an ingress controller and cloud load balancer, a NAT gateway.
- **Optional EKS phase:** estimate about $1 to $2 for one session, re-checked with current prices at the go/no-go step.
- **Actual spend:** *filled in at the end of the lab.*

## 12. Cleanup

*Planned:* `kind delete cluster` at the end of every session; check that no kind containers remain (`docker ps`). The registry keeps the images (public, free).

## 13. Results: before and after

*Filled in from lab measurements.*

## 14. Lessons learned

*Filled in during the build.*

## 15. Next

Phase 2: install and verify the tools (pinned, checksums checked), create the cluster from code, measure its memory use, and prove whether NetworkPolicy is enforced.
