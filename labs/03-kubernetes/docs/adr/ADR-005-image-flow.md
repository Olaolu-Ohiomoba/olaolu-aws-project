# ADR-005: Images built and scanned by CI; a deploy is a pull request that changes the image digest

- **Status:** Accepted
- **Date:** 2026-12-18
- **Lab:** 3 (Kubernetes platform: resource limits, autoscaling and GitOps)

## Context

The app (Lab 2's Python app) runs as a container image. Something must build it, scan it for known vulnerabilities, store it, and tell Argo CD (ADR-002) which version to run.

`main` is protected (Lab 1): changes need a pull request with required checks. A workflow that commits a new image tag to `main` would need to bypass that protection, and pull requests opened with a workflow's built-in token do not start the required checks.

GitHub Container Registry stores images next to the repository. A package published from a personal account starts **private** and does not inherit the repository's visibility; it can be made public, which cannot be undone ([GitHub docs](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility), checked 2026-12-18).

In March 2026 an attacker published a malicious Trivy release (0.69.4) and force-pushed almost every version tag of the `trivy-action` and `setup-trivy` GitHub Actions to malicious code (CVE-2026-33634; [Aqua advisory](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)). Workflows using those actions by tag ran the attacker's code with access to their secrets.

## Decision

- **On every pull request:** build the image and scan it with Trivy; the check fails on HIGH or CRITICAL vulnerabilities that have a fix. Required check.
- **Trivy is installed as a binary**, pinned to a version released after the incident and verified by checksum and signature, like the project's other tools. The `trivy-action` and `setup-trivy` actions are not used. All other actions stay pinned by full commit SHA.
- **On merge to `main`:** build, scan and push the image to `ghcr.io/olaolu-ohiomoba/...`, tagged with the commit SHA, using the workflow's built-in token with only `packages: write` added. No new secret.
- After the first push, the package is **made public** (a one-way change, done only with the owner's approval): the image holds only code that is already public, and the cluster can pull it without credentials.
- **A deploy is a normal pull request** that changes the image reference in the chart values to the new **digest**. It is reviewed, passes the required checks, and is what `git revert` undoes.

## Consequences

- Positive: nothing reaches the cluster without passing the scan and review; deploys and rollbacks are ordinary commits; no long-lived registry credential exists; the Trivy incident becomes a documented supply-chain lesson.
- Negative: a deploy needs one extra pull request after the image is pushed. Accepted: it is the reviewed, revertible step the lab is about.
- Scan results change over time as new vulnerabilities are published; a scan that passed may fail later on the same image. Expected; recorded when it happens.

## Implementation note (Phase 3, 2026-12-21)

- Built as decided: `lab3-image` on every pull request (required since 2026-12-21); `lab3-image-publish.yml` on `main` only; Trivy as a pinned binary, its Sigstore signature verified with cosign; images tagged with the commit SHA and recorded by digest.
- **Visibility differed from the plan.** The packages, pushed by the workflow and linked to this public repository, were **public at once**: the separate approval step never happened. GitHub's pages disagree on this, and the plan relied on the "private first" one without testing it. Reviewed and **accepted by the owner** (2026-12-21): the images contain only code that is already public. Whether public can be reversed was not tested.
- **The first push to a new package is refused** (`denied`) by GHCR, which still creates the package; the next push works. The publish step retries up to 3 times.
- The repository's role on the packages is Admin (set automatically); Write would be enough. Left as a possible tightening.

## Alternatives considered

1. **CI commits the new tag to `main`, or Argo CD Image Updater changes it.** Rejected: needs a bypass of branch protection or an extra writer with repository credentials.
2. **Keep the package private and give the cluster a pull credential.** Rejected: needs a long-lived GitHub token on the laptop, against the project's no-long-lived-keys rule.
3. **Load images straight into kind (`kind load`), no registry.** Rejected: nothing would prove that the deployed image is the one CI built and scanned.
4. **A different scanner (for example Grype).** Not chosen: Trivy is widely used and named in the roadmap; the incident is answered by how it is installed, not by avoiding it.
