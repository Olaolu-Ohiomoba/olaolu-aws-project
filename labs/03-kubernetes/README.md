# Lab 3: Kubernetes Platform: Resource Limits, Autoscaling and GitOps

> **Status: Phase 5 (GitOps with Argo CD and Kyverno policies) built and tested (2026-12-23); Phase 6 (RBAC and drills) next.** The cluster is built from code each session; sections below marked *planned* describe the agreed design and are rewritten as each phase is built and tested.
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

- Lab 1 complete (repository, branch protection, required checks); Lab 2's app (`labs/02-web-tier/ansible/roles/webapp/files/app.py`).
- Workstation: WSL 2 (Ubuntu 24.04) and Docker Desktop with WSL integration (engine 29.10.1), running.
- Tools, installed by [`cluster/install-tools.sh`](cluster/install-tools.sh) from the pins in [`cluster/versions.env`](cluster/versions.env) (SHA-256 checked; Helm's GPG signature and the Sigstore signatures of Trivy and the Kyverno CLI checked): kind v0.33.0, kubectl v1.36.8, Helm v4.3.3, cosign v3.1.7, Trivy v0.77.0, Kyverno CLI v1.20.0. Node image Kubernetes v1.36.4, pinned by digest. In the cluster (Phase 5): Argo CD v3.6.7 (chart 10.20.13) and Kyverno v1.20.0 (chart 3.10.0), pinned by version, checksum and image digest.
- Laptop budget (measured): the empty 3-node cluster uses about 0.85 GiB of the 15.5 GiB Docker can use (Phase 2); Argo CD and Kyverno add about 1.7 GiB (Phase 5).
- No AWS resources and no AWS credentials, except in the optional EKS phase.

## 6. Implementation

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Design: scope, decisions, fact checks, README skeleton, ADRs | Complete (2026-12-18) |
| 2 | Tools and cluster as code; memory measured; NetworkPolicy enforcement test | Complete (2026-12-19) |
| 3 | Container and image CI: Dockerfile, leaking test job, Trivy, registry | Complete (2026-12-21) |
| 4 | Helm chart and team guardrails (quotas, limits, network rules, Pod Security) | Complete (2026-12-22) |
| 5 | GitOps with Argo CD and policy as code with Kyverno, tested in CI | Complete (2026-12-23) |
| 6 | RBAC, autoscaling and the main drills (memory leak, `git revert` rollback, denied manual change, load test) | Built and tested (2026-12-31) |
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
| kind's documentation does not confirm that its default network plugin (kindnet) enforces NetworkPolicy. **Corrected in Phase 2:** kind's v0.24.0 release notes (2024-08-15) do announce it (through kube-network-policies); only the current documentation pages had been read | Prove enforcement with a deny test in Phase 2; Calico is the fallback (C-1). Proven in Phase 2: enforced, no Calico |
| The Trivy GitHub actions' version tags were force-pushed to malicious code in March 2026 (CVE-2026-33634) | Install the Trivy binary pinned and checksum-verified; no Trivy actions (C-3) |
| A new GitHub Container Registry package is private; making it public cannot be undone. **Corrected in Phase 3:** GitHub's pages disagree, and the packages published by our workflow, linked to this public repository, were public at once (anonymous pull worked). Whether public is one-way was not tested (the settings page offers "Change visibility") | Make it public after the first push, with explicit approval, so kind can pull without a token (C-2). In Phase 3 it was public without that step; reviewed and accepted by the owner, because the images contain only code that is already public |
| The LimitRange admission step changes pods before validating webhooks such as Kyverno run | Kyverno also checks the original manifests in CI, where no LimitRange has filled in limits (ADR-004) |
| Client certificates for people are issued through the Kubernetes CSR API (`kubernetes.io/kube-apiserver-client` signer, minimum lifetime 600 seconds, never approved automatically) | Daily read-only access by certificate; how the certificate's organisation field maps to groups is confirmed in Phase 6 (ADR-003) |
| ingress-nginx was retired in March 2026 | No ingress controller; k6 runs inside the cluster (B-7) |
| EKS: $0.10 per hour in standard support, $0.60 per hour in extended support; standard support covers 1.37, 1.36 and 1.35 | EKS only as a short, priced final session (A-1) |

**Problems found while designing (fixed before any code):** port-forward sends all load-test traffic to one pod, so the autoscaling test would be wrong (k6 moved into the cluster); a pull request opened by the CI token does not trigger required checks (deploys are normal PRs instead); without RBAC, "Git is the only way to change the cluster" would not be true (RBAC added).

### Phase 2: tools and cluster as code

**Goal:** every session builds the same cluster from code, in a known time and memory budget, with tools whose versions are pinned and verified; and find out, by testing, whether NetworkPolicy is enforced.

| Part | What was done | Result |
| --- | --- | --- |
| 2-A | Design P2-1 to P2-7: tools installed by a script from pinned checksums; kubectl within one minor version of the cluster; cluster config and `up`/`down` scripts in Git; memory measured; a NetworkPolicy test that can fail; a new CI job | Agreed; earlier decisions re-checked (ADR-001 and B-4 hold; Kubernetes 1.36 depended on Kyverno support) |
| 2-B | Versions and facts checked in release pages and official documentation (2026-12-18/19) | kind v0.33.0 is still the latest; kubectl v1.36.8; Helm v4.3.3 (checksum on the download site and in the release notes agree; GPG signature published); **Kyverno 1.20 supports Kubernetes 1.34 to 1.37** (C-4 confirmed); kind announced NetworkPolicy support in v0.24.0 (corrects Phase 1). Kubernetes 1.38 exists, but kind has no 1.38 node image: 1.36 kept |
| 2-C | [`cluster/install-tools.sh`](cluster/install-tools.sh) and [`cluster/versions.env`](cluster/versions.env): downloads over HTTPS only, checks each SHA-256, checks Helm's signature in a throwaway keyring against a pinned key fingerprint, installs into `~/.local/bin` only after every check passed | Two failure tests (wrong kind checksum; wrong Helm signing key): each stopped with an error, exit 1, nothing installed. Real run: all checks OK ([p2-01](evidence/p2-01-tool-install.txt)) |
| 2-D | [`cluster/kind-config.yaml`](cluster/kind-config.yaml) (cluster `lab3`: 1 control plane, 2 workers), [`cluster/up.sh`](cluster/up.sh) (pre-flight checks, create, wait for Ready, check each node's image digest, time, memory) and [`cluster/down.sh`](cluster/down.sh) (delete, check nothing is left) | Ready in 318 s the first time (node image download), **38–40 s** after that; 3 nodes v1.36.4; digest check 3 of 3; **about 855 MiB** for the idle cluster; `down` in 1–3 s with 0 containers left ([p2-02](evidence/p2-02-cluster-up.txt), [p2-03](evidence/p2-03-memory.txt), [p2-05](evidence/p2-05-cluster-down.txt)) |
| 2-E | [`tests/netpol-test.sh`](tests/netpol-test.sh): a server and two clients in three namespaces (pods meet Pod Security `restricted` and have limits); no policy, then default-deny, then an allow rule for one namespace | **6 of 6 checks passed**: both clients connect with no policy; both are blocked (TIMEOUT) by default-deny; only the allowed namespace connects again. kindnet enforces NetworkPolicy; Calico not needed (C-1 closed) ([p2-04](evidence/p2-04-netpol-test.txt)) |
| 2-F | New CI job `lab3-checks` in `.github/workflows/terraform-pr.yml`: shellcheck v0.12.0 (pinned, SHA-256 checked) on every Lab 3 script, and [`tests/check-pins.sh`](tests/check-pins.sh) (every tool has a SHA-256, every image a digest, the kind config sets no image of its own) | shellcheck found 4 real bugs (below), fixed; pin check: 6 of 6 OK on the real file, 3 of 3 planted problems reported in a failure test; local run of every job step OK; Checkov on the workflow: 0 failed. Scripts re-run after the fixes: same results |
| 2-G | Phase 2 write-up, evidence, knowledge check; PR #39 with a failure test | 10 of 10 checks green, including the new `lab3-checks`. Failure test: a commit putting back the SC2337 pipe race in `down.sh` turned `lab3-checks` red at the shellcheck step while the other 9 stayed green ([p2-06](evidence/p2-06-lab3-checks-red.png); taken while the other checks were still running, their final results read through the GitHub API); reverted. Finding: the pin check was skipped after shellcheck failed, so it now runs with `if: always()` (the job still fails if either step fails) |

**Measurements (lab measurements, 2026-12-19):**

| Measurement | Result |
| --- | --- |
| `up.sh`, first run (includes downloading the node image) | 318 s |
| `up.sh`, image cached (3 runs) | 38 s, 38 s, 40 s |
| Idle memory, 3 node containers | control plane 592 MiB, workers about 131 MiB each: about 855 MiB in total (estimate before measuring: 1.5–2.5 GiB) |
| `down.sh` | 1–3 s; 0 containers and no kubectl context left |
| NetworkPolicy test | 6 of 6 checks, about 95 s including setup and clean-up |

**Problems found and fixed:**

| Problem | Cause | Fix |
| --- | --- | --- |
| The node containers showed only `kindest/node:v1.36.4`, so `docker ps` could not prove the pinned digest was used | kind names the containers by tag; Docker stores this image by digest only | `up.sh` compares each node container's image ID with the pinned digest and stops on a mismatch (3 of 3 OK) |
| shellcheck SC2337 in 4 places: `cmd \| grep -q …` under `set -o pipefail` | `grep -q` exits at the first match; the command writing into the pipe can then fail, and `pipefail` turns a correct match into a random failure (`up.sh` could have refused a correct kind version) | `grep -q … <<<"$(cmd)"`: no pipe |
| shellcheck could not follow `source versions.env` | the `source=` hint is read relative to where shellcheck runs | `# shellcheck source=SCRIPTDIR/...` |
| gitleaks (generic-api-key) flagged `HELM_SIGNING_KEY_FPR` in `versions.env` before the push | The name contains `KEY` next to a long random-looking value; the value is the fingerprint of Helm's **public** release-signing key, published in Helm's `KEYS` file, not a secret | One-line `# gitleaks:allow` marker with the reason on that line (reviewed exception, only this line); not a renamed variable, which would hide the finding instead of recording the decision |
| shellcheck publishes no checksum file | — | Pinned the SHA-256 GitHub records for the release file (matched a download). Weaker than a checksum published by the authors: catches a changed or tampered download, not a bad upload. Accepted for a linter in a read-only job with no secrets |

**Not tested in Phase 2:** `up.sh` refusing a cluster that already exists, and the digest check failing on a wrong image. Both tested in Phase 4 (4-E, [p4-05](evidence/p4-05-open-phase2-tests.txt)).

### Phase 3: container and image CI

**Goal:** the Lab 2 app and the leaking test job run as small, non-root container images that CI builds, tests and scans on every pull request; only `main` publishes them, by digest.

| Part | What was done | Result |
| --- | --- | --- |
| 3-A | Design P3-1 to P3-8: optional `APP_SERVER_NAME` in the one copy of `app.py`; base image chosen by measurement; a separate leaker image; Trivy as a pinned, verified binary; a new PR job; a publish workflow on `main` only; a run under Pod Security `restricted`; failure tests | Agreed; earlier decisions re-checked (ADR-005 holds; C-3 stands) |
| 3-B | Facts checked (2026-12-20, release pages and GitHub docs) | Trivy v0.77.0 (2026-12-01): SHA-256 in the published checksum list equals GitHub's record of the file; each file has a Sigstore signature, so verifying it needs cosign (v3.1.7). CVE-2026-33634 hit Trivy 0.69.4 and the Docker Hub images 0.69.5/0.69.6: use the release file, not the Docker Hub image. GHCR: `contents: read` + `packages: write` are enough; a workflow push links the package to the repository. "A new package is private" turned out to be wrong here (see 3-G) |
| 3-C | `APP_SERVER_NAME` in [`app.py`](../02-web-tier/ansible/roles/webapp/files/app.py): when set (Kubernetes sets the pod name), the page shows it, HTML-escaped, and the app **never calls the metadata service**; unset, Lab 2 behaves as before. New test `test_server_name_skips_imds` | 7 of 7 app tests pass (the 6 old ones unchanged). A planted bug (metadata called anyway) made the new test fail; restored ([p3-01](evidence/p3-01-tools-cosign-trivy.txt)) |
| 3-D | cosign and Trivy added to the pinned tools: cosign by SHA-256; Trivy by SHA-256 **and** `cosign verify-blob` against its exact signer, `…/reusable-release.yaml@refs/tags/v0.77.0` (read from the signature's certificate, no wildcard). [`image/app.Dockerfile`](image/app.Dockerfile) and [`image/leaker.Dockerfile`](image/leaker.Dockerfile) (base pinned by digest, `USER 65534:65534`, root-owned read-only files, one `.dockerignore` per Dockerfile that admits only its source file), [`image/leaker/leaker.py`](image/leaker/leaker.py). Base measured: `python:3.15-slim` vs distroless | Signature check proven able to fail: wrong signer tag and a 1-byte change each stopped it ([p3-01](evidence/p3-01-tools-cosign-trivy.txt)). **Distroless chosen**: 0 fixable HIGH/CRITICAL findings vs 1, half the size (table below) ([p3-02](evidence/p3-02-base-image-comparison.txt)) |
| 3-E | [`tests/restricted-run.sh`](tests/restricted-run.sh): a namespace enforcing Pod Security `restricted`; a root pod must be rejected; the app pod must be admitted without warnings, be Ready, answer `/health`, show its pod name, run as uid 65534 and be unable to write its file system; the leaker job must be `OOMKilled` | All checks passed (twice in a row after a fix). Failure test: an image with `USER 0` was admitted (Pod Security reads the pod spec, not the image) and then stopped by the kubelet: `CreateContainerConfigError: container has runAsNonRoot and image will run as root` ([p3-03](evidence/p3-03-restricted-run.txt)) |
| 3-F | [`image/build-and-check.sh`](image/build-and-check.sh): one script for laptop, PR and publish (build both images; 7 smoke tests; Trivy check on both; runs every check, fails at the end). New PR job `lab3-image` (no credentials, pushes nothing). New workflow [`lab3-image-publish.yml`](../../.github/workflows/lab3-image-publish.yml): push to `main` with image changes only; `permissions: {}` with `contents: read` + `packages: write` for the one job; rebuilds and re-checks, pushes tag = commit SHA, writes the digests to the job summary. `install-tools.sh` can install only named tools | Locally: 9 of 9 checks; app built on the slim base failed the Trivy check (exit 1); Checkov on the workflows 356 passed, 0 failed; push step simulated against a throwaway local registry, both images pulled back by digest ([p3-04](evidence/p3-04-ci-local-simulation.txt)) |
| 3-G | PR #40 with a failure test | 11 of 11 checks green, including the new `lab3-image`. Failure test: a commit switching the app's base to the slim image turned `lab3-image` red at the Trivy check (`setuptools` CVE-2025-47273, HIGH, fixed in 78.1.1) while the other 10 stayed green ([p3-05](evidence/p3-05-lab3-image-red.png)); reverted, all green. `lab3-image` was not yet required, so merging stayed possible. **First publish after the merge failed**: `error from registry: denied` on the first push to a package that did not exist yet, which still created the package; a re-run pushed `lab3-app` and was refused on `lab3-leaker`'s first push in the same way, confirming the pattern. Fix in PR #41: up to 3 push attempts, 10 s apart, each logged. After its merge the publish run was green in 39 s, both images on the first attempt, digests in the job summary ([p3-06](evidence/p3-06-first-publish-summary.png), [p3-06a](evidence/p3-06a-publish-retry-log.png)). **The packages were public at once** ([p3-06b](evidence/p3-06b-packages-public.png)), without the approval step planned in ADR-005; reviewed and accepted by the owner. Published images pulled with no stored login, by digest, and run on a fresh cluster that pulled them from GHCR itself (no `kind load`): all `restricted` checks passed, and the image each pod ran equals the published digest ([p3-07](evidence/p3-07-published-images-restricted-run.txt)). `lab3-image` added to the required checks: 10 ([p3-08](evidence/p3-08-required-checks.png), [p3-08b](evidence/p3-08b-required-checks-api.txt)) |

**Measurements (lab measurements, 2026-12-20; Trivy 0.77.0, vulnerability database of 2026-12-20):**

| Measurement | `python:3.15-slim` | distroless `python3-debian13` (chosen) |
| --- | --- | --- |
| Image size (`docker images`) | 183 MB | 90.6 MB |
| Python | 3.15.3 | 3.13.5 (Debian's) |
| All findings | 205 (52 HIGH) | 261 (41 HIGH) |
| Findings with a fix available | 3 (1 HIGH: setuptools CVE-2025-47273) | 0 |
| Trivy check (HIGH/CRITICAL, fixable) | Fails | Passes (leaker image too) |

| Measurement | Result |
| --- | --- |
| Tool install (kind, kubectl, Helm, cosign, Trivy; all checks) | 38 s |
| `build-and-check.sh` on the laptop (images cached) | 6.8 s; in CI the `lab3-image` job took 31 s |
| `up.sh` / `kind load` (both images) / `restricted-run.sh` | 39–43 s / 8.8 s / 13.9 s |
| Leaker under a 64 MiB limit | killed at 50 MB held, exit 137 (Docker and Kubernetes) |

**Trade-offs of distroless, accepted:** no shell or package manager (debugging needs `kubectl debug` with a temporary debug container); Python is Debian's 3.13, not 3.15 (the app uses only the standard library; its tests pass on 3.13); it has **more** unfixed findings than slim (261 vs 205). The check deliberately ignores findings with no fix available, because nothing can be done about them yet; they are visible in every scan.

**Problems found and fixed:**

| Problem | Cause | Fix |
| --- | --- | --- |
| Both images failed to start: `can't open file '/app/app.py': Permission denied` | `COPY --chmod=0444` also sets that mode on the `/app` folder it creates; a folder without the execute bit cannot be entered | `--chmod=0555`: root-owned, readable and enterable, still not writable (checked: write refused) |
| An immediate rerun of `restricted-run.sh` failed: namespace "is being terminated" | The clean-up deletes the namespace without waiting | The script waits until an old namespace is gone before starting; proven with two runs back to back |
| The publish summary would print a broken image name for a registry with a port | `${ref%%:*}` cuts at the **first** colon (`localhost:5555/...`) | `${ref%:*}` (last colon). Found by simulating the push against a local registry; `ghcr.io` has no port, so it would have stayed hidden |
| shellcheck SC2337 in the new script | Same pipe race as Phase 2 (`curl … \| grep -q`) | `grep -q … <<<"$(curl …)"` |
| A local clean-up deleted the wrong image | Images were removed by image ID, which a pulled copy shared with `lab3-app:local` | Rebuilt; clean up by name only |
| First publish failed: `error from registry: denied` on push, right after a successful login | GHCR refused the **first** push to a package that did not exist yet, but created the package; the next push worked (seen for both packages). Described in several project issue reports, not in GitHub's documentation | Push step retries up to 3 times, 10 s apart; a lasting error still fails after the third attempt. Tested with a fake `docker` in 4 cases (denied once, denied 3 times, no digest, all OK) |
| Packages public without the planned approval | Two GitHub pages disagree on visibility; the "private first" one was relied on without a test | Accepted by the owner (images contain only public code); fact rows corrected; lesson below |
| `lab3-image` showed in the ruleset form but was not required | The new check had been added on the page but the ruleset was not saved | Saved; checked through the API (9 before, 10 after) rather than trusting the page |

**Known limits:**
- The vulnerability database changes daily, so an image that passed may fail later with no code change. That is the intended behaviour: a new fixable CVE should block.
- cosign itself is checked by SHA-256 only: nothing trusted is available yet to verify its signature.
- The repository's role on both packages was **Admin**, set automatically when the workflow created them ([p3-06b](evidence/p3-06b-packages-public.png)); the workflow only needs write. Lowered to Write in Phase 4 ([p4-09](evidence/p4-09-package-role-write.png)).
- The images are not signed yet (cosign signing of our own images is a stretch item, Phase 7); the digest recorded by the publish run is what ties a deploy to the scanned build.
- The required `checkov` job scanned Terraform and workflows only. The Dockerfiles pass Checkov's Dockerfile checks (32 passed, 4 skipped with reasons: `FROM ${BASE}` cannot be resolved, and Kubernetes ignores `HEALTHCHECK`); added to the required job in Phase 4.

### Phase 4: Helm chart and team guardrails

**Goal:** the app is installed by a Helm chart that only accepts an image digest and meets Pod Security `restricted`; each team namespace has a quota, default and maximum container limits, deny-by-default network rules and Pod Security `restricted`; and a test proves on a real cluster, in CI, that each guardrail stops what it should.

| Part | What was done | Result |
| --- | --- | --- |
| 4-A | Design P4-1 to P4-9: chart `charts/web`; plain YAML per team namespace; default-deny in and out with named exceptions; quota and limit numbers from measurement; a guardrails test that checks the normal case first; a timed manual install as the "before" for GitOps; a CI job running a real kind cluster; Phase 3 fixes (package role, Dockerfile scan); the two open Phase 2 tests | Agreed; earlier decisions re-checked (B-6, ADR-004, ADR-005 digest only, B-7 hold). Rejected: image tags, Kustomize, ingress-only deny, guessed numbers, schema-only CI |
| 4-B | Facts checked in official documentation (2026-12-21), then resource use measured on the cluster | Helm 4 supports chart `apiVersion: v2` unchanged (v3 charts are experimental); Pod Security labels pinned to `v1.36` for predictable behaviour; a quota on limits rejects any container without limits unless a LimitRange fills in defaults, and two LimitRanges make the default unpredictable; GitHub's `ubuntu-latest` runner has 4 vCPU and 16 GB. Measured: app 15.5 MB idle, 16 MB and about 0.6 of a core per copy under 661 requests/s; leaker 8.8 MB at start. **Every node reports the whole laptop (16 CPU, 15.5 GiB) as allocatable**, so the scheduler sees three times the real memory: the quota is the real limit ([p4-01](evidence/p4-01-resource-measurements.txt)) |
| 4-C | [`charts/web`](charts/web/): Deployment (2 copies, image `repository@digest` only, pod and container settings for `restricted`, `runAsUser` 65534 stated in the pod spec, no service-account token, pod name as `APP_SERVER_NAME`, `/health` probes, requests 50m/32Mi, limits 500m/64Mi, rolling update that adds a copy before removing one, copies spread over nodes), internal Service, autoscaler template off until metrics-server exists. [`values.schema.json`](charts/web/values.schema.json) also requires `runAsNonRoot: true`, a read-only root file system, no privilege escalation, a `sha256:` digest and at most 4 copies | 7 tests: a missing digest, a tag, `runAsNonRoot: false` and 7 copies were all refused; the autoscaler renders only when enabled. **Finding: `helm lint --strict` passes when the required digest is missing** (it only logs a warning); `helm template` fails with "image.digest is required" ([p4-10](evidence/p4-10-chart-checkov-ci-simulation.txt)) |
| 4-D | [`platform/teams/`](platform/teams/): one file per namespace (`team-web`, `team-batch`, `load-test`): Pod Security `restricted` in enforce, warn and audit modes pinned to `v1.36`; one LimitRange (default 50m/32Mi request, 200m/64Mi limit, maximum 1 CPU/256Mi); a ResourceQuota (numbers below) that also allows no LoadBalancer or NodePort Services; `default-deny-all` (in and out); DNS out to the cluster DNS pods only; `team-web` accepts port 8080 from `load-test` only, and `load-test` may send only there | 17 objects, all created on the first apply |
| 4-E | Platform applied and the chart installed by hand, timed; [`tests/guardrails-test.sh`](tests/guardrails-test.sh) written (16 checks, below; the clients are the app image itself); every check made to fail on purpose; the two open Phase 2 tests | Manual `helm install --wait`: **11.2 s**, both copies Ready on different nodes, no Pod Security warnings; the kubelet's health checks are not blocked by default-deny on kindnet ([p4-02](evidence/p4-02-platform-and-manual-install.txt)). Guardrails test, first version: 15 of 15 twice in a row, once the quota check was fixed (problems below) ([p4-03](evidence/p4-03-guardrails-test.txt)). Failure tests found **two gaps in the test** (fixed, below; check N7 added); then each removed guardrail turned the test red at its matching checks, and 16 of 16 passed again once restored ([p4-04](evidence/p4-04-guardrails-failure-tests.txt)). `up.sh` refuses an existing cluster and leaves it untouched; an unpinned node image is refused by the digest check; a wrong but well-formed app digest makes `helm install --wait` fail with `ErrImagePull` ([p4-05](evidence/p4-05-open-phase2-tests.txt)) |
| 4-F | New CI job `lab3-cluster`: installs kind, kubectl and Helm with the same checked script; chart lint; `helm template` **must fail** without a digest and with a tag; Checkov's Kubernetes checks on the rendered chart and platform; then `up.sh`, platform, timed `helm install`, guardrails test, diagnostics on failure, `down.sh` always. The cluster exists only inside the runner and gets no credentials; CI still never touches the laptop cluster (Phase 1 design decision). The required `checkov` job now also scans Dockerfiles | Local run of every job step: passed in 171 s. Checkov: Kubernetes 90 passed, 0 failed; Dockerfiles 32 passed, 4 skipped with reasons; Terraform and workflows 0 failed ([p4-10](evidence/p4-10-chart-checkov-ci-simulation.txt)) |
| 4-G | PR #43 with a failure test; required check; package role | 12 of 12 checks green; `lab3-cluster` **152 s** on the runner (Ubuntu 26.04.1, read from the job log) ([p4-06](evidence/p4-06-pr43-checks-green.png)). Failure test: a commit deleting `allow-web-from-load-test` turned `lab3-cluster` red at the guardrails step with exactly the two N3 failures, 14 checks still passing, clean-up still run, the other 11 checks green ([p4-07](evidence/p4-07-lab3-cluster-red.png)); reverted, green. `lab3-cluster` required before merging: 11 checks ([p4-08](evidence/p4-08-required-checks.png), [p4-08b](evidence/p4-08b-required-checks-api.txt)). The repository's role on both packages lowered from Admin to Write ([p4-09](evidence/p4-09-package-role-write.png)). The next run, on the docs-only commit, **failed once** at N6 with an empty result: a timing fault in the test, diagnosed, fixed and run 3 times back to back before pushing (problems below, [p4-11](evidence/p4-11-flaky-n6-diagnosis-and-fix.txt)) |

**Guardrails test** ([`tests/guardrails-test.sh`](tests/guardrails-test.sh)): admission A1 a root pod is rejected in each of the 3 namespaces; A2 a container with no resources gets the LimitRange defaults; A3 a 512Mi container is rejected; A4 asking for 7 web copies gives 6 pods and the Deployment reports `exceeded quota`; A5 a NodePort Service is refused. Network, normal case first: N1 a namespace with no policies reaches the internet and resolves the web Service; N2 DNS works from `load-test`; N3 `load-test` reaches the web Service and more than one pod answers; N4 `team-batch` → web blocked; N5 no-policy namespace → web blocked (web's incoming rule on its own); N6 web → internet blocked; N7 no-policy namespace → `team-batch` pod blocked. "Blocked" means 3 failed connections in a row (timeout or refused; every block here was a timeout).

**Quotas (sized from the 4-B measurements):**

| Namespace | Pods | Requests CPU / memory | Limits CPU / memory | Sized for |
| --- | --- | --- | --- | --- |
| `team-web` | 6 | 500m / 256Mi | 3 / 512Mi | 4 copies (future autoscaler maximum), +1 during a rolling update, +1 spare |
| `team-batch` | 3 | 300m / 192Mi | 1 / 256Mi | the leaker job and retries |
| `load-test` | 2 | 200m / 128Mi | 2 / 256Mi | one load-generator pod at 1 core |

**Measurements (lab measurements, 2026-12-21/22):**

| Measurement | Result |
| --- | --- |
| App memory, idle / under load | 15.5 MB / 16 MB (limit 64Mi) |
| App CPU under load (661 requests/s from one load pod, 0 errors) | 0.55–0.61 of a core per copy (limit 0.5: slowed, not killed, under heavy load; the answer is more copies) |
| Manual `helm install --wait` (images cached) | 11.2 s on the laptop, 9–13 s in CI and the local simulation |
| Guardrails test (passing runs) | 58–71 s on the laptop, 62 s in CI |
| `lab3-cluster` job | 148–152 s in CI (estimate before measuring: 4–7 minutes); 171 s simulated on the laptop |

**Problems found and fixed:**

| Problem | Cause | Fix |
| --- | --- | --- |
| A chart with no digest passed `helm lint --strict` | Helm's lint treats a missing `required` value as a warning | The CI job also runs `helm template` without a digest and with a tag, and fails unless both are refused |
| The quota check passed, then failed on an immediate re-run | Kubernetes merges similar events after 10 into one "(combined from similar events)" event (seen in the raw events), and on the next re-run no new event appeared at all (I believe the event recorder's rate limit; not checked in the documentation) | The test reads the Deployment's `ReplicaFailure` condition instead: set while the quota blocks a pod, removed once healthy, checked absent before scaling. Re-runs green |
| Deleting `team-batch`'s `default-deny-all` left the test green | The DNS rule is itself an outgoing rule, so outgoing traffic stayed denied (correctly); what opened was **incoming** traffic, and no check covered it | New check N7; the test clients now run the app so they listen on 8080 (a pod with nothing listening refuses a connection even with no policy) |
| Deleting `team-batch`'s LimitRange crashed the test instead of reporting | Without defaults the quota rejects the pod ("must specify limits.cpu"), and the script stopped on the error | A2 reports the rejection as a failed check; the run ends red with the reason |
| `lab3-cluster` failed on a docs-only commit: N6 "expected block, last result ''" (passed in 6 earlier runs) | After A4 scales back to 2, "rolled out" is reported while the removed pods are still listed as Terminating, sorted by name; N6 took the first listed pod, which then vanished, so every `kubectl exec` failed, and the script hid exec errors (`2>/dev/null`) | Wait until exactly 2 web pods exist; N6 uses a Ready pod that is not being deleted; a failed exec now reports `EXECFAIL <reason>` and never counts as blocked. Reproduced locally (Terminating pods listed right after "rolled out"); 3 runs back to back green ([p4-11](evidence/p4-11-flaky-n6-diagnosis-and-fix.txt)) |

**Known limits:**
- `up.sh` checks the node image digest **after** creating the cluster, so a failed check leaves a cluster behind (`down.sh` removes it in 2 s).
- `lab3-cluster` installs the last **published** app image (by digest); each pull request's own image is tested by `lab3-image`. A new app version is tested with the chart once a deploy PR changes the digest.
- "Blocked" accepts a refused connection as well as a timeout; on kindnet every block was a timeout.
- With 6 copies the web namespace reaches the pod limit and the CPU-limit total at the same time (6 × 500m = 3), so a change to the chart's CPU limit changes which limit blocks first.
- The autoscaler is off until metrics-server is installed in a later phase; quotas and limits are sized for this laptop, not for production.
- The package role Write is not yet proven by a publish: re-running the last publish would rebuild the images and move the `6ff250b` tag to new digests, so the proof comes with the next real publish (a lasting `denied` would fail it loudly).

### Phase 5: GitOps with Argo CD, and Kyverno policies tested in CI

**Goal:** nothing is installed in the cluster by hand except Argo CD; Argo CD installs the team platform, Kyverno, its policies and the app from Git, and puts back anything changed by hand; Kyverno refuses images from other registries, images by tag and containers without explicit requests and limits; the policies are tested in CI with good and bad examples, and the whole stack is rebuilt from Git and tested on every pull request.

| Part | What was done | Result |
| --- | --- | --- |
| 5-A | Design P5-1 to P5-8: Argo CD by Helm chart, pinned and signature-checked, then an "app of apps" from `gitops/`; Kyverno and its policies as two Argo CD apps; three policies; CLI tests with good and bad examples; a fail-closed test; CI switched to GitOps at the pull request's commit | Agreed; earlier decisions re-checked (ADR-002 and ADR-004 hold, with the notes added in this phase). Rejected: installing Kyverno by script (not GitOps), Kyverno's legacy `ClusterPolicy` (refused by Kyverno 1.20, below) |
| 5-B | Facts checked (2026-12-22, release pages, chart files and source) | Argo CD v3.6.7 (supports Kubernetes 1.34–1.37); chart 10.20.13 with the same SHA-256 in the chart index, GitHub's record of the file and a download, and a valid PGP signature from the key in Argo CD's README. **Kyverno 1.20 no longer enforces its legacy `ClusterPolicy` type: it refuses to create one**, so the policies use the new `ValidatingPolicy` (CEL rules). Kyverno CLI v1.20.0: SHA-256 plus a Sigstore signature from Kyverno's release workflow. Argo CD self-heal backs off: 2 s, then ×3 each time, up to 5 min |
| 5-C | [`cluster/bootstrap-gitops.sh`](cluster/bootstrap-gitops.sh): downloads the Argo CD chart, checks its SHA-256 and signature, installs it with images pinned by digest into a namespace enforcing Pod Security `restricted`, prints the first admin password once (never in CI) and deletes its Secret, creates the `root` Application for a branch or commit, and waits until every Application is Synced and Healthy. [`gitops/root/`](gitops/root/) creates the apps in order (sync waves) | Argo CD in 57 s; `platform` and `web` Synced and Healthy at 79 s; guardrails test 16 of 16 against the GitOps-installed app. Self-heal: a manual scale-down was undone in 1 s, then 7.4 s, 50 s and 158 s on repeats (the documented back-off); a deleted NetworkPolicy came back in about 0.25 s every time ([p5-01](evidence/p5-01-gitops-bootstrap-and-self-heal.txt)) |
| 5-D | Kyverno CLI pinned and checked (SHA-256 + signer); three `ValidatingPolicy` rules in [`policies/`](policies/): [`allowed-registry`](policies/allowed-registry.yaml) (only `ghcr.io/olaolu-ohiomoba/`), [`image-by-digest`](policies/image-by-digest.yaml), [`require-requests-limits`](policies/require-requests-limits.yaml) (CPU and memory, requests and limits, every container incl. init containers); Deny mode, webhook failure policy `Fail`, also checked on Deployments, Jobs and CronJobs before any pod exists; system namespaces excluded by name. [`policies/tests/`](policies/tests/): 11 example manifests. Kyverno chart 3.10.0 (SHA-256 in 3 places) with its 7 images pinned by digest, as Argo CD apps `kyverno` (wave 1, server-side apply, namespace enforcing `restricted`) and `kyverno-policies` (wave 2); `check-pins.sh` also compares the chart version Argo CD installs with `versions.env` | `kyverno test`: 35 of 35 expectations met; a wrong expectation turns it red; a wrong signer stops the CLI install. Bootstrap from the branch: **5 apps Synced and Healthy in 154 s**; policies ready; a Deployment by tag refused in the cluster. Pod Security runs **before** Kyverno, so a pod failing both is refused by Pod Security first ([p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt)) |
| 5-E | Outage drills, then Kyverno checks added to [`tests/guardrails-test.sh`](tests/guardrails-test.sh) (K1–K7, below); a built-in `ValidatingAdmissionPolicy`, [`protect-kyverno.yaml`](policies/protect-kyverno.yaml), and `replicas: 1` stated in the Kyverno app | **Scaling Kyverno's admission controller to 0 removes Kyverno's own webhook, so pods are admitted unchecked (fails open)**, even with the failure policy `Fail`; Kyverno does this on a clean shutdown (upstream issues [#6554](https://github.com/kyverno/kyverno/issues/6554), [#19195](https://github.com/kyverno/kyverno/issues/19195)). With Kyverno hung (process frozen) the webhook stays and pods are **refused after 10 s** (fails closed). Measured without the new protection: Argo CD restored the replica in 4.4 s, but policies were off for **about 38 s**. With it, scaling to 0 or deleting the controller is refused. Guardrails test 24 of 24, twice in a row and again after the push; each of the 4 protections deleted in turn turned its checks red ([p5-03](evidence/p5-03-kyverno-outage-drills.txt)) |
| 5-F | [`tests/policy-check.sh`](tests/policy-check.sh) (P1 `kyverno test`; P2 the chart rendered with the digest from [`gitops/web/values.yaml`](gitops/web/values.yaml) must pass all 3 policies, with the expected number of passes; P3 the bad examples must fail). New CI job `lab3-policy` (installs and checks cosign, the Kyverno CLI and Helm; checks the Kyverno chart's SHA-256 and signature; runs `policy-check.sh`). `lab3-cluster` now reads the digest from `gitops/web/values.yaml` and bootstraps Argo CD at the pull request's own commit, instead of a manual `helm install` | Failure tests on copies: a tag in the deploy file and a weakened registry policy each turned it red. Checkov on the workflow: 256 passed, 0 failed. Local simulation: `lab3-policy` 75 s; bootstrap at the full commit SHA (the `root` app tracked that exact commit), 5 apps in 177 s, guardrails 24 of 24 |
| 5-G | PR #44 with a failure test | 13 of 13 checks green; on the runner (Ubuntu 26.04.1) `lab3-policy` 10 s and `lab3-cluster` **276 s** (159 s in Phase 4). Failure test: a commit deploying `digest: latest` turned `lab3-policy` red at P2 (9 s) and `lab3-cluster` red at its digest step (6 s), the other 11 green ([p5-04](evidence/p5-04-lab3-policy-red.png)); reverted, 13 of 13 green. After the merge, `lab3-policy` was made a required check (12 required, [p5-05](evidence/p5-05-required-checks.png)) |

**Kyverno checks in the guardrails test** (pods that meet Pod Security `restricted`, so Kyverno is the one deciding; server dry runs): K1 an image from another registry is refused; K2 an image by tag is refused; K3 a Deployment by tag is refused before any pod exists; K4 a container without limits is refused where no LimitRange fills them in; K5 `kube-system` is excluded (an outside image is admitted there); K6 scaling Kyverno's admission controller to 0, or deleting it, is refused; K7 with Kyverno hung, a valid team pod is refused.

**Measurements (lab measurements, 2026-12-22/23):**

| Measurement | Result |
| --- | --- |
| Deploy: manual `helm install --wait` (Phase 4, the "before") | 11.2 s, digest typed by hand |
| Deploy: GitOps bootstrap from Git, empty cluster to 5 apps Synced and Healthy | 154–214 s on the laptop (Argo CD itself 55–57 s); digest read from Git |
| Memory added by Argo CD / by Argo CD and Kyverno | about 0.8 GiB / about 1.7 GiB (`free -m`) |
| Self-heal after a manual scale-down | 1 s; on repeats 7.4 s, 50 s, 158 s (back-off) |
| Kyverno outage: hung / scaled to 0 without protection | valid pod refused after 10 s / bad pod admitted for about 38 s |
| Guardrails test (24 checks) | 102–108 s on the laptop |
| CI: `lab3-policy` / `lab3-cluster` | 9–10 s / 276 s (estimate before measuring: 7–10 minutes) |

**Problems found and fixed:**

| Problem | Cause | Fix |
| --- | --- | --- |
| Kyverno's legacy `ClusterPolicy` could not be used | Kyverno 1.20 refuses to create the legacy types and its CLI blocks them (chart README, release notes) | `ValidatingPolicy` (`policies.kyverno.io/v1`) with CEL rules |
| A test row for an excluded namespace passed whatever result was expected, even "fail" | The Kyverno CLI marks such rows "Excluded" and counts them as passed | The exclusion is proven on the cluster instead (K5) |
| `kyverno apply` exits 0 when given no resources | A chart that failed to render would pass silently | `policy-check.sh` requires exactly "workloads × 3" passes |
| Scaling Kyverno to 0 switched policy enforcement off | Kyverno deletes its webhook on a clean shutdown; `failurePolicy: Fail` only covers a Kyverno that is down or unreachable | Built-in `ValidatingAdmissionPolicy` refuses scale below 1 and delete (no webhook to remove); `replicas: 1` stated so Argo CD also reverts a scale-down |
| The first version of that protection let `kubectl scale --replicas=0` through (found by K6) | A `Scale` object leaves `replicas` out when it is 0; the rule read "absent" as "not set" | Absent counts as 0 for a `Scale`, as 1 (the default) for a Deployment; scale 0 refused, 1 and 2 allowed |
| Blocking Kyverno with a NetworkPolicy did not make pods fail closed in the test (admitted for 60 s, twice); it had worked once right after a Kyverno restart | I believe the API server keeps using its open connection to Kyverno (not checked further) | K7 freezes Kyverno's process (SIGSTOP) on its node instead: the webhook stays, nothing answers |
| Two failure tests printed FAIL but the script exited 0 | `kpod … \| refused …` ran the check in a pipeline subshell, so the failure count was lost: CI would have stayed green | Input by process substitution, no pipe; both failure tests re-run, exit 1 |
| A Deployment without resources was refused even in `team-web`, which has a LimitRange | Kyverno checks the Deployment itself; a LimitRange fills in only pods | Kept strict (teams state resources; the LimitRange is the backstop for bare pods); A4 now uses its own Deployment with resources, instead of scaling `web`, which Argo CD now owns |
| `root` stayed OutOfSync, retrying with back-off | Argo CD adds two pre-delete finalizers to the `kyverno` app, because the chart has Helm pre-delete hooks; Git listed only one | All three finalizers listed in Git; `root` Synced 4 minutes after a fresh bootstrap |
| Argo CD could not read a local Git server during development | A plain HTTP file server cannot answer Git's smart protocol ("failed to list refs") | Test from a pushed branch, then from the commit SHA (as CI does) |

**Known limits:**
- Uninstalling Kyverno is now a break-glass step: the chart's pre-delete hook scales Kyverno to 0, which `protect-kyverno` refuses until its binding is deleted (with Argo CD's self-heal paused, or it comes back).
- Anyone with cluster-admin can still delete the protection or Kyverno's webhook configuration; Phase 6 (RBAC) makes routine access read-only.
- A deleted NetworkPolicy was re-created in about 0.25 s every time, with no back-off, unlike a scaled Deployment; not explained yet.
- Argo CD and Kyverno run one copy each (single-node lab); a hung Kyverno blocks every team pod until it answers (that is the intended fail-closed behaviour).
- The admin password is printed once on the laptop; Argo CD's interface is reached only by port-forward; Argo CD's own permissions are still broad (ADR-002).
- `lab3-cluster` tracks the pull request's head commit, which works for pushes to this repository; a pull request from a fork would need its commit fetchable here.

### Phase 6: RBAC, autoscaling and the main drills

**Goal:** people get read-only access with short-lived certificates, and Git (through Argo CD) stays the only routine way to change the cluster; the app scales out under load and back in afterwards; the main drills run under load and are measured: a new version deployed by commit, a bad release stopped and rolled back with `git revert`, a leaking batch job contained, a manual change refused.

| Part | What was done | Result |
| --- | --- | --- |
| 6-A | Design P6-1 to P6-8: three identities by client certificate (viewer, two team developers) with bindings in Git, applied by a new Argo CD app; an access test with real certificates; metrics-server and the web autoscaler; our own k6 image (no policy exception for `load-test`); drills on a branch that Argo CD tracks, not on `main`; CI runs the access test and a metrics check, the timing-sensitive drills run on the laptop | Agreed. Earlier decisions re-checked: ADR-003 holds (Phase 5 made it more important: anyone with admin rights can delete the Kyverno protection); the load test inside the cluster, through the Service, holds; the `team-web` quota (6 pods) fits an autoscaler maximum of 4. Rejected: impersonation (`--as`) only, which tests the rules but not the certificate; a Kyverno exception for k6; bad releases merged to `main`; every drill in CI |
| 6-B | Facts checked (2026-12-23, Kubernetes, Argo CD and release pages; read from the cluster) | The API server takes the **username from the certificate's common name and the groups from its organisation fields** (closes the ADR-003 open point). `expirationSeconds` is honoured (minimum 600 s). **A client certificate cannot be revoked**, so the short lifetime is the control. The built-in `view` role: get/list/watch, no Secrets, no exec, no port-forward, but pod logs. Argo CD checks Git every 120 s plus up to 60 s. **The autoscaler measures CPU against the request (50m), not the limit**, so 70% is 35m per pod; it waits 5 minutes before scaling down. metrics-server v0.9.2 (newer than the chart's 0.9.0); k6 v2.4.0 (checksums file, no signature). The chart had no way to switch the app's health fault on |
| 6-C | [`cluster/issue-cert.sh`](cluster/issue-cert.sh): a private key made on the laptop (never printed, kept only inside a kubeconfig file readable by the owner alone), a certificate request to the cluster's client-certificate signer with a 1–12 hour lifetime, approved with the admin kubeconfig (a listed break-glass task); it refuses `system:` and `kubeadm` names. [`platform/rbac/access.yaml`](platform/rbac/access.yaml): `platform-viewers` get `view` everywhere, `team-web-devs` and `team-batch-devs` get `view` in their own namespace; applied by the Argo CD app `access`. [`tests/rbac-test.sh`](tests/rbac-test.sh): 4 identities with real 1-hour certificates (one with no bindings), the identity the API server sees, 26 allow/deny questions and 4 real attempts that must be refused | **34 of 34** in 15 s, with the rules applied by hand and then by Argo CD (6 apps in 153 s). Failure tests: the viewers' rule deleted turned exactly the 3 "can read" checks red; `edit` given to web developers turned 4 checks red; 7 bad certificate requests refused, nothing issued (my first version of this test used a user name refused for its length, so the group refusals never ran: retested). Drill: the viewer's `kubectl scale` was refused (Forbidden); the same change made with the admin kubeconfig was undone by Argo CD in **0.96 s**, and the viewers' rule deleted with it came back in **0.51 s** ([p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt)) |
| 6-D | metrics-server as an Argo CD app ([`gitops/root/templates/metrics-server.yaml`](gitops/root/templates/metrics-server.yaml)), chart 3.14.0 and image v0.9.2 pinned in `versions.env` and compared by `check-pins.sh`; the web autoscaler (2–4 pods at 70% CPU) switched on in [`gitops/web/values.yaml`](gitops/web/values.yaml); a `healthFault` chart value (off by default) for the bad-release drill. The `lab3-k6` image ([`image/k6.Dockerfile`](image/k6.Dockerfile)): BuildKit refuses the k6 download unless its SHA-256 matches; distroless static base; user 65534; built, smoke-tested (k6 sends 20 requests to the app container) and scanned by the same script as the app. [`tests/metrics-check.sh`](tests/metrics-check.sh): the metrics API answers and the autoscaler reads CPU | metrics-server chart SHA-256 the same in 3 places (no chart signature is published); **the image is signed by the Kubernetes release identity**, verified with the exact signer, a wrong signer refused. **The Trivy gate failed on the k6 image: 5 fixable HIGH findings in the upstream k6 binary** (Go 1.26.11, `golang.org/x/net` 0.62.0), and no k6 release was clean. **Decision (owner): a time-limited exception**, [`image/k6.trivyignore.yaml`](image/k6.trivyignore.yaml): 4 CVE IDs, the k6 binary only, each with a reason and the expiry 2027-01-31, after which the gate fails again by itself; rejected: building k6 from source with our own dependency changes. Tested: with the exception the gate passes; expired, it fails on all 4; one entry removed, it fails on exactly that one. On the cluster: 7 apps in 176 s; metrics check, access test and guardrails test all pass with the autoscaler on. Load from a pod in `load-test`: 38 requests/s for 2 minutes did not scale; 181 requests/s scaled web to 4 pods **32 s** into the step; after the load stopped, back to 2 about **5 minutes** later; **0 errors in 37,114 requests** ([p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt)) |
| 6-E | Drills on the branch `lab3-phase6-drills`, which Argo CD tracked; load from [`drills/run-k6.sh`](drills/run-k6.sh) (k6 by digest as a Job in `load-test`, a constant 50 requests/s through the Service, every failed request printed with a timestamp) | **Deploy by commit** (new digest): Argo CD rolled it out with **30 of 30,001 requests failed** while the old pods stopped. Fixed with a 5 s pause before stop (below); proof run **0 of 30,001** ([p6-06](evidence/p6-06-deploy-by-commit-and-prestop-fix.txt)). **Bad release** (`healthFault: true`): one new pod never became Ready and the rolling update **stopped with the old pods serving, 0 failed requests**; Argo CD showed the app Degraded after the 10-minute deadline. **`git revert`**: healthy **4 min 16 s** after the push when waiting for Argo CD, **19 s** with a manual refresh ([p6-07](evidence/p6-07-bad-release-and-git-revert.txt)). **Leaking job** (new Argo CD app `batch`): killed at its 64Mi limit (OOMKilled, exit 137) 3 times, then Failed and shown Degraded; web 0 restarts, 0 failed requests; the node rose about 60 MiB per try and fell straight back; twice. Recovery by commit: app, Job and pods gone **48 s** after the push ([p6-08](evidence/p6-08-leaking-job-contained.txt)) |
| 6-F | CI: `lab3-image` and the publish workflow build, check and publish `lab3-k6`; `lab3-policy` also checks the metrics-server chart's SHA-256 and the image signature; `lab3-cluster` also runs `rbac-test.sh` and `metrics-check.sh`, and each of its three cluster tests now runs whenever the cluster was bootstrapped | PR #45: 13 of 13 green, `lab3-cluster` 301–303 s. Failure test: the viewers' rule deleted turned `lab3-cluster` red at the access test, 31 passed and 3 failed ([p6-03](evidence/p6-03-lab3-cluster-red-access.png)); the metrics check after it was **skipped**, so a second problem could have stayed hidden: fixed, all three tests now run. A Galaxy outage blocked `lab2-checks` for a day: fixed in PR #46 (below). Merged; the publish run (46 s) published all three images ([p6-04](evidence/p6-04-publish-with-k6.png)); the `lab3-k6` package's repository role set to Write ([p6-05](evidence/p6-05-k6-package-role-write.png)) |
| 6-G | This write-up, control matrix rows, knowledge check; the drill branch, with the fixes, as the pull request | PR #47 from the drill branch: 13 of 13 green after one re-run (the first run was red on a registry rate limit, [p6-09](evidence/p6-09-lab3-cluster-bootstrap-fail.png), below) |

**The rollout gap found by the first drill.** When Kubernetes stops a pod it removes it from the Service and sends it SIGTERM **at the same time**; the app (from Lab 2) stops listening at once on SIGTERM, so for a moment requests are still routed to a pod that refuses them. The chart now gives each container Kubernetes' built-in **preStop sleep of 5 s** (`preStopSleepSeconds`, 0–20, 0 turns it off; no shell needed, the image has none), so a stopping pod keeps serving while it is taken out of the Service. The fix's own rollout still dropped requests, because the pods it stopped were the old ones without the pause; the next rollout, with every stopped pod paused, dropped none. Rejected: changing the app to keep serving after SIGTERM (systemd in Lab 2 relies on the current behaviour; the pause is the standard Kubernetes place for this).

**Measurements (lab measurements, 2026-12-23 to 2026-12-31):**

| Measurement | Result |
| --- | --- |
| Access test (34 checks, 4 fresh certificates) | 15 s |
| Manual change made with admin access, undone by Argo CD | scale-down 0.96 s; deleted access rule 0.51 s |
| Autoscaler at 38 / 181 requests/s | no scale-out / 2 → 4 pods in 32 s; back to 2 about 5 minutes after the load; 0 of 37,114 errors |
| Push to Argo CD acting (no refresh) | 22 s to 5 min 7 s over 8 pushes (expected at most about 3 minutes) |
| Rollout of 2–3 pods, one at a time | 15–20 s |
| Requests failed during a rollout under load: before / after the 5 s pause | 30 of 30,001 / 0 of 30,001 (control with no change: 0 of 30,001) |
| Bad release: requests failed while it was stuck | 0 |
| `git revert` of a bad release: push to healthy | 4 min 16 s waiting for Argo CD; 19 s with a manual refresh (4 s from the refresh) |
| Leaking job: killed after / retries / app impact | about 3 s / 2, waiting about 10 s then 20 s / 0 restarts, 0 failed requests |
| Recovery of the leak by commit: push to app and pods gone | 48 s |
| CI: `lab3-cluster` with the access and metrics tests | 301–448 s (estimate before measuring: 6–7 minutes) |

**Problems found and fixed:**

| Problem | Cause | Fix |
| --- | --- | --- |
| A rollout under load dropped requests (30 of 30,001) | Kubernetes removes a stopping pod from the Service while it signals it; the app stops listening at once | 5 s preStop sleep in the chart; proven with 0 of 30,001 |
| My first test of the Trivy exception "proved" the gate fails when the exception has expired, but it proved nothing | Trivy could not read the file (a `: ` inside an unquoted reason is YAML for a new key), so every run failed with a parse error that looked like the gate working | Reasons quoted; the three tests re-run reading Trivy's own messages |
| metrics-server's image signature was "not found" | cosign 3 expects the newer signature format; Kubernetes images are still signed in the older one | `cosign verify --new-bundle-format=false` with the exact signer; a wrong signer is refused |
| Checkov failed the k6 Dockerfile: "use COPY instead of ADD" | ADD is deliberate: the only instruction that downloads a URL and enforces its SHA-256 | Reasoned skip on that line |
| `metrics-check.sh` stopped after its first line, with no message | `read` returns an error when its input has no final newline, and `set -e` then stops the script silently | A newline added |
| `lab3-cluster` skipped the metrics check after the access test failed | A later step runs only if every earlier one passed | Each cluster test runs whenever the bootstrap succeeded |
| The k6 Job for a 25-minute drill stopped after 20 minutes and its summary was lost | My harness set a fixed 20-minute limit on the Job | The limit is the run plus 5 minutes; the window that was not measured is stated in p6-07 |
| `lab2-checks` went red on a Lab 3 pull request with no Lab 2 change | Ansible Galaxy answered HTTP 503 for over a day, and the required check downloaded `ansible.posix` from it at run time (as a version range, not a pin) | PR #46: `ansible.posix` 2.2.2 installed from its GitHub repository at the release commit (no release files are published, so Git's commit check, SHA-1, is the pin); lint passed with Galaxy still down; a wrong commit stops the install |
| My autoscaler watch printed the wrong column (the maximum, 4, instead of the current count) | A column number off by one | Timings taken from the autoscaler's own events instead; the evidence says so |
| `lab3-cluster` went red on PR #47 at the GitOps bootstrap, with no related change | Amazon's public registry answered `429 Too Many Requests` for Argo CD's Redis image (anonymous pulls are rate-limited, and GitHub's runners share addresses); Redis never started and `helm --wait` stopped after 5 minutes ([p6-09](evidence/p6-09-lab3-cluster-bootstrap-fail.png), [p6-09b](evidence/p6-09b-lab3-cluster-diagnostics-redis.png)). The same commit bootstrapped on the laptop in 151 s | Read the cause first, then re-ran the job: green (448 s). Recommended: copy the image, at the same digest, into this repository's registry, so CI pulls only from GitHub and quay.io |

**Known limits:**
- A client certificate cannot be revoked; the lifetime (1 hour in tests, up to 12 hours by the script) is the only control. Approving certificates needs the admin kubeconfig (a listed break-glass task).
- Argo CD noticed a push after 22 s to 5 min 7 s, longer than its documented interval allows; not explained. A manual refresh cut a rollback to 19 s; in production a webhook from GitHub does this, which a laptop cluster cannot receive.
- In two runs a few isolated requests timed out within about 2 minutes after the set of pods changed (4 and 7 requests); never in the control run or the proof run. Not explained.
- With the autoscaler on, a fresh Deployment starts at 1 pod until the autoscaler's first check.
- metrics-server on kind runs with `--kubelet-insecure-tls`, and its registration tells the API server not to verify its certificate (`insecureSkipTLSVerify`). Lab-only.
- The `lab3-k6` image carries 4 accepted HIGH findings until 2027-01-31 (k6 only; it runs for minutes, reaches only web on port 8080, non-root, read-only, no listening port).
- `lab3-cluster` pulls Argo CD's Redis image anonymously from Amazon's public registry; a rate limit there turns the check red until a re-run.
- The drills ran on the laptop, not in CI; their numbers are lab measurements from one machine. Images are not rebuilt byte for byte: every publish gives new digests even when the code has not changed.

## 7. Testing and validation

| Test | Phase | Result | Evidence |
| --- | --- | --- | --- |
| Tool install stops on a wrong checksum and on a wrong signing key (nothing installed) | 2 | Passed (2 of 2 failure tests) | [p2-01](evidence/p2-01-tool-install.txt) |
| Cluster from code: 3 nodes Ready, pinned image digest on every node | 2 | Passed (4 runs) | [p2-02](evidence/p2-02-cluster-up.txt) |
| NetworkPolicy enforced (no policy / default-deny / selective allow) | 2 | Passed (6 of 6, twice) | [p2-04](evidence/p2-04-netpol-test.txt) |
| `down.sh` leaves no containers or context | 2 | Passed | [p2-05](evidence/p2-05-cluster-down.txt) |
| shellcheck and pin check (`lab3-checks`); pin check reports planted problems | 2 | Passed locally and on PR #39; failure test (SC2337 put back) turned the check red | [p2-06](evidence/p2-06-lab3-checks-red.png) |
| App unit tests, including `APP_SERVER_NAME` never calling the metadata service | 3 | 7 of 7; a planted bug caught | [p3-01](evidence/p3-01-tools-cosign-trivy.txt) |
| Trivy signature check fails on a wrong signer and on a changed file | 3 | Passed (2 of 2 failure tests) | [p3-01](evidence/p3-01-tools-cosign-trivy.txt) |
| Image smoke tests: `/health`, pod name, uid 65534, read-only, clean stop; leaker stops at its limit and is killed at 64 MiB | 3 | 9 of 9 checks (laptop and CI) | [p3-04](evidence/p3-04-ci-local-simulation.txt) |
| Trivy check blocks fixable HIGH/CRITICAL findings | 3 | Slim base: red locally and on PR #40; distroless: green | [p3-02](evidence/p3-02-base-image-comparison.txt), [p3-05](evidence/p3-05-lab3-image-red.png) |
| Pod Security `restricted`: root pod rejected, app admitted without warnings, leaker `OOMKilled`; root image stopped by the kubelet | 3 | Passed; failure test as expected | [p3-03](evidence/p3-03-restricted-run.txt) |
| Publish from `main` only: images rebuilt, re-checked, pushed; push retried on a first-push refusal | 3 | First run failed (first push refused), fixed, then green in 39 s | [p3-06](evidence/p3-06-first-publish-summary.png), [p3-06a](evidence/p3-06a-publish-retry-log.png) |
| Published images pulled anonymously by digest and run under `restricted` on a fresh cluster; image run = published digest | 3 | Passed (all checks, 27 s including the pulls) | [p3-07](evidence/p3-07-published-images-restricted-run.txt) |
| Chart refuses a missing digest, a tag, `runAsNonRoot: false` and more than 4 copies; renders the autoscaler only when enabled | 4 | All refused as expected by `helm template`; `helm lint` alone did not refuse a missing digest (finding). Digest and tag cases run in every `lab3-cluster` run | [p4-10](evidence/p4-10-chart-checkov-ci-simulation.txt), [p4-06](evidence/p4-06-pr43-checks-green.png) |
| Team guardrails on a real cluster: 7 admission and 9 network checks (normal case first) | 4 | First version 15 of 15 twice in a row; 16-check version green locally and on PR #43, then one timing failure in CI (N6); after the fix 16 of 16, 3 runs back to back | [p4-03](evidence/p4-03-guardrails-test.txt), [p4-04](evidence/p4-04-guardrails-failure-tests.txt), [p4-06](evidence/p4-06-pr43-checks-green.png), [p4-11](evidence/p4-11-flaky-n6-diagnosis-and-fix.txt) |
| Each guardrail removed in turn turns the test red at its matching checks (allow rule, deny-all, LimitRange); in CI too | 4 | Passed after two gaps in the test were fixed | [p4-04](evidence/p4-04-guardrails-failure-tests.txt), [p4-07](evidence/p4-07-lab3-cluster-red.png) |
| `up.sh` refuses an existing cluster; unpinned node image refused; wrong app digest fails the install | 4 | Passed (3 of 3) | [p4-05](evidence/p4-05-open-phase2-tests.txt) |
| Checkov: Kubernetes checks on the rendered chart and platform; Dockerfiles in the required job | 4 | 90 passed, 0 failed; Dockerfiles 32 passed, 4 skipped with reasons | [p4-10](evidence/p4-10-chart-checkov-ci-simulation.txt) |
| Argo CD chart and Kyverno CLI and chart: SHA-256 and signature checked; a wrong signer stops the install | 5 | Passed; failure test as expected | [p5-01](evidence/p5-01-gitops-bootstrap-and-self-heal.txt), [p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt) |
| GitOps bootstrap from Git: every app Synced and Healthy; a manual change undone by self-heal | 5 | Passed (3 full bootstraps of all 5 apps, 154–214 s, plus the first 3-app run; self-heal 1 s, with back-off on repeats) | [p5-01](evidence/p5-01-gitops-bootstrap-and-self-heal.txt), [p5-03](evidence/p5-03-kyverno-outage-drills.txt) |
| Kyverno policy tests with good and bad manifests: every bad one refused, every good one accepted; a wrong expectation fails | 5 | 35 of 35 (CLI); in `lab3-policy` on every pull request | [p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt), [p5-04](evidence/p5-04-lab3-policy-red.png) |
| What will be deployed (chart + digest from Git) passes the policies; a tag in the deploy file fails | 5 | Passed; failure test red on PR #44 | [p5-04](evidence/p5-04-lab3-policy-red.png) |
| Kyverno in the cluster: K1–K7 (registry, tag, Deployment by tag, no limits, exclusion, scale-to-0 protection, fail closed when hung) | 5 | 24 of 24 guardrail checks in 4 runs (laptop, after the push, CI simulation); each protection removed turned its checks red | [p5-03](evidence/p5-03-kyverno-outage-drills.txt) |
| People get the access the rules give and no more: identity from the certificate, 26 allow/deny questions, 4 real attempts refused, with real short-lived certificates | 6 | 34 of 34 (rules by hand, then by Argo CD; in `lab3-cluster` on every pull request); each rule broken turned its checks red | [p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt), [p6-03](evidence/p6-03-lab3-cluster-red-access.png) |
| The certificate script refuses built-in names, bad names and lifetimes | 6 | 7 of 7 refused, nothing issued | [p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt) |
| metrics-server chart and image checked (SHA-256; signature with the exact signer) | 6 | Passed; wrong signer refused; a wrong pin turns `check-pins.sh` red | [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| k6 image: checksum enforced, non-root, runs against the app; Trivy gate with a time-limited exception | 6 | Bad checksum refused; 20 of 20 requests; exception tested with, expired, one entry removed | [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| Autoscaler: scales out under load, back in afterwards, no errors | 6 | 2 → 4 pods in 32 s at 181 requests/s; back to 2 after about 5 minutes; 0 of 37,114 errors | [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| Deploy by commit under load drops no requests | 6 | Failed first (30 of 30,001), fixed (5 s pause), then 0 of 30,001 | [p6-06](evidence/p6-06-deploy-by-commit-and-prestop-fix.txt) |
| A bad release is stopped by the rolling update and rolled back with `git revert` | 6 | Stopped with 0 failed requests, twice; healthy 4 min 16 s / 19 s after the revert was pushed | [p6-07](evidence/p6-07-bad-release-and-git-revert.txt) |
| A leaking batch job is contained by its limit; recovery by commit | 6 | 3 × OOMKilled, twice; app unaffected; removed 48 s after the push | [p6-08](evidence/p6-08-leaking-job-contained.txt) |

## 8. Failure and recovery

**Phase 5 drills (Kyverno outage):** scaled to 0, Kyverno removed its own webhook and a bad pod was admitted (fails open) until the protection was added; hung, Kyverno blocked pods after 10 s (fails closed); details in Phase 5 and [p5-03](evidence/p5-03-kyverno-outage-drills.txt).

**Phase 6 drills (under load, 50 requests/s):** a viewer's manual change was refused, and the same change made with break-glass access was undone by Argo CD in under a second ([p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt)); a new version deployed by commit first dropped 30 of 30,001 requests, then none after the fix ([p6-06](evidence/p6-06-deploy-by-commit-and-prestop-fix.txt)); a bad release stopped with the old pods serving and was rolled back with `git revert` in 4 min 16 s, or 19 s with a manual refresh ([p6-07](evidence/p6-07-bad-release-and-git-revert.txt)); a leaking job was killed at its limit three times and removed by commit in 48 s, with no effect on the app ([p6-08](evidence/p6-08-leaking-job-contained.txt)). Rollback runbook in short: revert the commit, push, refresh the app if waiting costs more than a minute, then check the app is Synced and Healthy and the error rate is back to 0.

## 9. Security considerations

**Built in Phase 3:** images from a distroless base (no shell, no package manager), running as uid 65534 with root-owned, read-only files; pods with `runAsNonRoot`, no privilege escalation, all Linux capabilities dropped, the default seccomp profile and a read-only root file system; the app does not call the metadata service when it runs in a pod; images scanned on every pull request and again before publishing; publishing only from `main`, with the workflow's own short-lived token and only `packages: write`; scanner and its verifier pinned and signature-checked.

**Built in Phase 4:** a chart that installs only by digest and refuses unsafe values; team namespaces that reject anything below Pod Security `restricted` (pinned to v1.36); deny-by-default traffic in and out, with DNS only to the cluster DNS and one named app flow; per-team quotas and default and maximum container limits; no team can expose a Service outside the cluster (no LoadBalancer or NodePort); all of it tested on a throw-away cluster on every pull request; the repository's role on the image packages lowered to Write.

**Built in Phase 5:** only Argo CD is installed by hand, from a checksum- and signature-checked chart with images pinned by digest; Argo CD pulls from the public repository, so GitHub holds no cluster credentials; changes made by hand are undone; Argo CD's first admin password is shown once (never in CI) and its Secret deleted; its interface is reached only by port-forward. Kyverno admits only images from this repository's registry, by digest, with explicit requests and limits; it fails closed when it does not answer, and a built-in admission policy stops it being scaled to 0 or deleted. Argo CD and Kyverno run under Pod Security `restricted`.

**Built in Phase 6:** people get read-only access through short-lived client certificates (the key never leaves the laptop, built-in names are refused, lifetime up to 12 hours); the access rules are in Git and Argo CD puts them back if deleted; Secrets, exec and port-forward are denied to every person's identity; the load-test image is built from a checksum-checked k6 release, runs as non-root and is scanned like the app, with a recorded exception that expires; metrics-server's chart and image are checked before use. Known lab-only exceptions: metrics-server runs with `--kubelet-insecure-tls`, and its registration skips verifying its certificate (`insecureSkipTLSVerify`).

## 10. Controls and compliance

Rows in the portfolio [control matrix](../../docs/compliance/control-matrix.md#lab-3-kubernetes-platform-limits-autoscaling-gitops) (NIST IDs checked against the OSCAL catalogue, Rev. 5.2.0):

| # | Control | NIST SP 800-53 Rev. 5 | Phase | Evidence |
| --- | --- | --- | --- | --- |
| 3.01 | Images are scanned before merge and before publishing; fixable HIGH/CRITICAL findings block | RA-5; RA-5(2) | 3, 6 | [p3-02](evidence/p3-02-base-image-comparison.txt), [p3-05](evidence/p3-05-lab3-image-red.png), [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| 3.02 | Tools and cluster components are installed only after checksum and, where published, signature checks | SI-7(15); CM-14 | 2, 3, 5, 6 | [p2-01](evidence/p2-01-tool-install.txt), [p3-01](evidence/p3-01-tools-cosign-trivy.txt), [p5-01](evidence/p5-01-gitops-bootstrap-and-self-heal.txt), [p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt), [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| 3.03 | Containers run with least functionality and least privilege | CM-7; AC-6 | 3 | [p3-02](evidence/p3-02-base-image-comparison.txt), [p3-03](evidence/p3-03-restricted-run.txt) |
| 3.04 | Images are built and tested by CI on every pull request, and the test is shown to fail | SA-11 | 3 | [p3-04](evidence/p3-04-ci-local-simulation.txt), [p3-05](evidence/p3-05-lab3-image-red.png) |
| 3.05 | Only reviewed code on `main` can publish images, with a short-lived token limited to packages; what runs is pinned to the published digest | CM-5; AC-6 | 3, 4 | [p3-06](evidence/p3-06-first-publish-summary.png), [p3-07](evidence/p3-07-published-images-restricted-run.txt), [p3-08b](evidence/p3-08b-required-checks-api.txt), [p4-09](evidence/p4-09-package-role-write.png) |
| 3.06 | Team namespaces deny all traffic in and out by default; only DNS and named flows are allowed | SC-7; SC-7(5) | 4 | [p4-03](evidence/p4-03-guardrails-test.txt), [p4-04](evidence/p4-04-guardrails-failure-tests.txt) |
| 3.07 | One team cannot take the cluster's CPU, memory or pod capacity from another | SC-6 | 4, 6 | [p4-01](evidence/p4-01-resource-measurements.txt), [p4-03](evidence/p4-03-guardrails-test.txt), [p6-08](evidence/p6-08-leaking-job-contained.txt) |
| 3.08 | Secure pod settings are enforced at admission and by the chart, pinned to a version | CM-6 | 4 | [p4-02](evidence/p4-02-platform-and-manual-install.txt), [p4-03](evidence/p4-03-guardrails-test.txt), [p4-10](evidence/p4-10-chart-checkov-ci-simulation.txt) |
| 3.09 | Teams cannot expose Services outside the cluster | CM-7 | 4 | [p4-03](evidence/p4-03-guardrails-test.txt) |
| 3.10 | Guardrails are tested on a real cluster on every pull request, and the test is shown to fail | SA-11 | 4, 6 | [p4-06](evidence/p4-06-pr43-checks-green.png), [p4-07](evidence/p4-07-lab3-cluster-red.png), [p6-03](evidence/p6-03-lab3-cluster-red-access.png) |
| 3.11 | Only images from this repository's registry, by digest, with explicit requests and limits are admitted to team namespaces | CM-7(5); CM-6 | 5 | [p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt), [p5-03](evidence/p5-03-kyverno-outage-drills.txt) |
| 3.12 | The cluster's configuration comes from Git; changes made by hand are undone automatically | CM-2; CM-6(1) | 5 | [p5-01](evidence/p5-01-gitops-bootstrap-and-self-heal.txt) |
| 3.13 | The policy engine fails closed when it does not answer, and cannot be switched off by scaling it to 0 | SC-24 | 5 | [p5-03](evidence/p5-03-kyverno-outage-drills.txt) |
| 3.14 | Policies are tested in CI with good and bad examples, together with what will be deployed, and the test is shown to fail | SA-11 | 5 | [p5-02](evidence/p5-02-kyverno-policies-and-gitops.txt), [p5-04](evidence/p5-04-lab3-policy-red.png) |

| 3.15 | People get read-only access by default, only through named groups and only where needed | AC-6; AC-3 | 6 | [p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt), [p6-03](evidence/p6-03-lab3-cluster-red-access.png) |
| 3.16 | People's cluster credentials are individual, short-lived certificates issued only with approval; built-in admin groups cannot be issued | IA-2; IA-5(2) | 6 | [p6-01](evidence/p6-01-rbac-certificates-and-access-matrix.txt) |
| 3.17 | The app adds capacity under load, within its team's quota | SC-5(2) | 6 | [p6-02](evidence/p6-02-metrics-server-and-autoscaling.txt) |
| 3.18 | A bad release stops before users are affected and is rolled back from Git, timed | SI-17; CP-10 | 6 | [p6-06](evidence/p6-06-deploy-by-commit-and-prestop-fix.txt), [p6-07](evidence/p6-07-bad-release-and-git-revert.txt) |

*Planned for later phases:* CIS Kubernetes Benchmark (version pinned when used) and NIST SP 800-190 (Application Container Security Guide). Implements controls aligned to these frameworks; not a compliance claim.

## 11. Cost by design

- **Main lab: $0.** Everything runs on the laptop; no AWS resources.
- **Avoided:** a long-running EKS cluster ($0.10 per hour in standard support, $0.60 per hour in extended support; [AWS EKS pricing](https://aws.amazon.com/eks/pricing/), checked 2026-12-18), an ingress controller and cloud load balancer, a NAT gateway.
- **Optional EKS phase:** estimate about $1 to $2 for one session, re-checked with current prices at the go/no-go step.
- **Actual spend:** *filled in at the end of the lab.*

## 12. Cleanup

The `lab3-cluster` CI job builds its cluster inside the GitHub runner and runs `down.sh` even when a step fails; the runner is discarded after the job. Every laptop session ends with [`cluster/down.sh`](cluster/down.sh): it deletes the cluster and fails unless no kind containers and no `kind-lab3` kubectl context are left (verified in every Phase 2 session, [p2-05](evidence/p2-05-cluster-down.txt)). The node image stays in Docker's local cache (about 1 GB) so the next `up` takes about 40 s. GitHub Container Registry keeps the published images (public packages are free); nothing to delete per session.

## 13. Results: before and after

*Filled in from lab measurements.*

## 14. Lessons learned

- **When two official pages disagree, test the uncertain behaviour on something harmless before relying on it** (Phase 3: package visibility). The approval step for going public was planned around the page that turned out to be wrong for this setup.
- **Simulate what you cannot run yet.** A throwaway local registry found a real bug in the publish step before the first publish; it could not have found the GHCR first-push refusal, which only the real registry showed.
- **Read state from the API, not from a form.** A check shown in the ruleset page was not in force until saved.
- **A blocking control needs two layers when one cannot see everything.** Pod Security reads the pod spec; only the kubelet sees the image's user (Phase 3 failure test).
- **A test is only proven once it has failed for the right reason.** Deleting each guardrail in turn found two gaps in the Phase 4 test: a missing incoming rule went unnoticed, and a missing LimitRange crashed the script instead of reporting.
- **Test an object's status, not its events.** Events are merged, rate-limited and expire after an hour; the Deployment's own condition is reliable on every run.
- **A required check that fails at random is worse than no check.** Do not re-run a red check to get green: read why it failed first. The one CI failure was a race in the test (a pod picked while being deleted), and a hidden error message made it look like an empty result.
- **A linter is not a test.** `helm lint` passed a chart that could not be installed; the CI job now proves the guard by making it fail.
- **A fail-closed setting is only as good as the ways the component can stop.** Kyverno's `Fail` covered a hung Kyverno, not a clean scale to 0, because Kyverno removes its own webhook on the way out; only a drill showed it, and only a second, built-in control closed it.
- **Self-heal is not prevention.** Argo CD put Kyverno back in 4 s, but policies were off for 38 s while it started.
- **A failure test also tests the test.** Deleting each policy in turn showed the script printing FAIL and exiting 0 (a pipeline subshell); without the failure test CI would have stayed green.
- **Measure before sizing.** Every node reported the whole laptop as free, so without a quota the scheduler would hand out three times the real memory.
- **A drill that passes the threshold can still find a bug.** The first deploy drill stayed under the 1% error limit, but every failure lined up with a pod stopping; reading the timestamps found the cause.
- **A fix has to be proven by the next change, not by its own.** The pause's own rollout still dropped requests, because the pods it stopped did not have it yet.
- **A failure test can fail for the wrong reason.** The expired-exception test went red because Trivy could not read the file, not because the exception had expired. Read the tool's own message before counting a red as a pass.
- **A required check that needs an outside service is only as available as that service.** A Galaxy outage blocked every merge for a day.
- **An exception should end by itself.** The k6 Trivy exception expires, so the gate goes red again without anyone having to remember it.
- **Under GitOps, a person with admin rights still cannot make a change stick.** RBAC stops the change; self-heal undoes the break-glass one.
- **The slow part of a Git rollback is noticing the commit, not rolling back.** Minutes of waiting, seconds of work.

## 15. Next

Phase 7 (stretch, optional): a disruption budget and node drain, further failure drills, image signing. Then Phase 8 (EKS session, after a go/no-go check) and Phase 9 (wrap-up). Recommended from Phase 6: investigate the slow and the isolated timeouts after pod changes; a webhook-style refresh for rollbacks; move `lab3-k6` to a k6 release without the 4 findings before 2027-01-31; copy Argo CD's Redis image (same digest) into this repository's registry, so CI no longer depends on a rate-limited public registry.
