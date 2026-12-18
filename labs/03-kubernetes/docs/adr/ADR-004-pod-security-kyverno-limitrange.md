# ADR-004: Pod Security for pod hardening, Kyverno for the rest, LimitRange as the safety net

- **Status:** Accepted
- **Date:** 2026-12-18
- **Lab:** 3 (Kubernetes platform: resource limits, autoscaling and GitOps)

## Context

Three Kubernetes features can each check or change a pod before it runs, and their rules overlap:

- **Pod Security Admission** (built in) applies the Pod Security Standards per namespace. The `restricted` level requires non-root containers, `allowPrivilegeEscalation: false`, all Linux capabilities dropped, a seccomp profile (`RuntimeDefault` or `Localhost`) and no hostPath volumes ([Kubernetes docs](https://kubernetes.io/docs/concepts/security/pod-security-standards/), checked 2026-12-18).
- **Kyverno** (a policy engine, installed as admission webhooks) can enforce custom rules, such as required limits, banned image tags and allowed registries. Its command-line tool can test policies against YAML files without a cluster.
- **LimitRange** (built in) fills in default requests and limits for containers that have none, and can set minimums and maximums.

Kubernetes runs all mutating admission steps, including LimitRanger, before validating webhooks ([Kubernetes docs](https://kubernetes.io/docs/reference/access-authn-authz/admission-controllers/), checked 2026-12-18). So in a namespace with a LimitRange, a Kyverno rule that rejects pods without limits would see the filled-in defaults and never fire there.

## Decision

- **Pod Security Admission `restricted`** (enforce) on `team-web`, `team-batch` and `load-test`. The namespaces of Argo CD, Kyverno and system components get the level they need, documented with the reason.
- **Kyverno, in Enforce mode, only for what Pod Security cannot do:** requests and limits stated explicitly; no `:latest` tag (or no tag); images only from this repository's GitHub Container Registry path (`ghcr.io/olaolu-ohiomoba/`). System namespaces are excluded, documented.
- **Kyverno policies are tested in CI** with the Kyverno command-line tool against good and bad example manifests; this is a required check. The "explicit limits" rule bites here, on the manifests in Git.
- **LimitRange and ResourceQuota** in each team namespace are the in-cluster safety net: anything without limits that reaches the cluster gets defaults, and the namespace as a whole cannot exceed its quota.

## Consequences

- Positive: each rule lives in one place; built-in features do what they are built for; the policy tests run on every pull request, not once.
- Negative: two places to look when a pod is rejected (Pod Security message or Kyverno message); both are documented in a runbook. Kyverno's admission webhooks are a component that can fail: if Kyverno is down, its webhook failure setting decides whether pods are blocked or let through; the chosen setting is recorded when Kyverno is installed (Phase 5).

## Alternatives considered

1. **Kyverno for everything, including pod security.** Rejected: duplicates a built-in, maintained feature.
2. **Pod Security Admission only, no Kyverno.** Rejected: cannot require limits, ban `:latest` or restrict registries, and gives no policy-as-code testing.
3. **Kyverno rejects missing limits in the cluster, no LimitRange.** Rejected: leaves no default if a rule is excluded or Kyverno is down.
