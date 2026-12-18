# ADR-002: Install only Argo CD by hand; Argo CD installs everything else from Git

- **Status:** Accepted
- **Date:** 2026-12-18
- **Lab:** 3 (Kubernetes platform: resource limits, autoscaling and GitOps)

## Context

The lab's production problem includes manual `kubectl` changes: the cluster drifts from Git and a bad release has no clean rollback. GitOps solves this by making a controller inside the cluster apply what is in Git and undo anything else.

Something has to install that controller first. This is the same bootstrap problem as Lab 1's state bucket: one component is set up by hand, then code takes over.

There are two ways to connect Git and a cluster. In a **push** model, CI holds cluster credentials and runs `kubectl apply` or `helm upgrade`. In a **pull** model, a controller in the cluster reads the repository. GitHub's runners cannot reach a cluster on the laptop anyway, and storing cluster credentials in GitHub would add a secret to protect.

## Decision

- The `up` script (ADR-001) installs **only Argo CD**, from its Helm chart with the chart version pinned.
- Argo CD then installs everything else from the `gitops/` folder of the public repository: metrics-server, Kyverno, the platform (namespaces, quotas, limits, network rules, RBAC, policies) and the workloads.
- Argo CD tracks `main`, with **automated sync, self-heal and prune**: a change made by hand is reverted, and an object deleted from Git is removed from the cluster.
- **Pull model:** Argo CD reads the public repository without credentials; GitHub holds no cluster credentials.
- Argo CD's web interface is reached only by `kubectl port-forward`. Its initial admin password is read once from its Secret, which is then deleted; it is never committed.

## Consequences

- Positive: Git is the source of truth; a rollback is a `git revert`; GitHub cannot change the cluster; a manual change is visible and undone.
- Negative: Argo CD's own components and its default permissions are broad (it can change the whole cluster). Compensating controls: only Argo CD writes routinely (ADR-003), changes reach it only through reviewed pull requests on a protected `main`, and its interface is not exposed. Narrowing Argo CD's own permissions is a future improvement.
- Argo CD itself is not managed by Argo CD in this lab; its version is changed in the `up` script, through a pull request.
- Phase 4 installs the app once by hand with Helm before Phase 5 hands the work to Argo CD, so the difference is visible.

## Alternatives considered

1. **Install every component with `helm install` from the script.** Rejected: not GitOps; a rollback is not a `git revert`; drift is not detected.
2. **Push model: CI runs `helm upgrade` against the cluster.** Rejected: needs cluster credentials in GitHub and a network path from GitHub's runners to the laptop.
3. **Flux instead of Argo CD.** Not chosen: both are pull-based GitOps tools; Argo CD is the one named in the roadmap, and its web interface makes sync and drift easy to show as evidence.
