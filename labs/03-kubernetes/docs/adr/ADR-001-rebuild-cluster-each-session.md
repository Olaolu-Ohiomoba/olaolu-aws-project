# ADR-001: Rebuild the kind cluster from code every session

- **Status:** Accepted
- **Date:** 2026-12-18
- **Lab:** 3 (Kubernetes platform: resource limits, autoscaling and GitOps)

## Context

Lab 3 runs on a local kind cluster: Kubernetes nodes run as containers in Docker Desktop on the laptop (WSL 2, 15 GiB of memory visible to WSL, checked 2026-12-18). The cluster, Argo CD, Kyverno and the workloads need several GB of that memory while they run; the exact figure is measured in Phase 2.

A kind cluster is meant to be disposable. Kept for days, it tends to break when Docker Desktop or Windows restarts, and changes made by hand during troubleshooting stay in it unseen. The lab's claim is that the platform is defined in Git; that claim is only proven if the platform can be recreated from Git.

kind's release notes say a node image must be pinned by its `@sha256` digest to be sure it is the image built for that kind release (kind v0.33.0, checked 2026-12-18).

## Decision

- The cluster is defined in `cluster/` (kind config: 1 control-plane node and 2 workers; Kubernetes 1.36 node image pinned by digest) with an `up` script and a `down` script.
- **Every session starts with `up` and ends with `down` (`kind delete cluster`).** Nothing runs between sessions.
- After `up`, everything inside the cluster comes from Git through Argo CD (ADR-002). A full rebuild is timed and recorded as a lab measurement (Phase 5).

## Consequences

- Positive: each session proves the platform can be rebuilt from code; no hidden manual changes survive; laptop memory is free between sessions.
- Negative: a few minutes at the start of each session to rebuild. Anything kept only inside the cluster is lost at `down`; that is acceptable because the lab keeps no data that is not in Git (images are in the registry, evidence is saved to files during the session).
- Kubernetes 1.36 is the version still in EKS standard support until 2027-08-02 ([AWS EKS versions](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html), checked 2026-12-18), so the optional EKS phase can use the same version.

## Alternatives considered

1. **Keep one cluster running across sessions.** Rejected: uses memory all the time, breaks on restarts, and lets drift build up unseen.
2. **Manage the kind cluster with Terraform (community kind provider).** Rejected: a non-HashiCorp provider and a state file for something deliberately disposable; Terraform stays for AWS (the EKS phase).
