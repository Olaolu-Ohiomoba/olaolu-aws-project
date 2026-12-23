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

## Phase 5 note (2026-12-23)

- **Policy type:** Kyverno 1.20 no longer enforces its legacy `ClusterPolicy` and refuses to create one, so the rules are `ValidatingPolicy` resources (CEL). Same decision, new resource type.
- **Webhook failure setting:** `failurePolicy: Fail` (fail closed), chosen and tested: with Kyverno hung, a valid team pod is refused after 10 s.
- **Gap found and closed:** scaled to 0 or deleted, Kyverno removes its own webhook, so `Fail` no longer applies and pods are admitted unchecked (about 38 s even with Argo CD self-heal). A built-in `ValidatingAdmissionPolicy` ([`policies/protect-kyverno.yaml`](../../policies/protect-kyverno.yaml)), which has no webhook, now refuses both. Uninstalling Kyverno is therefore a break-glass step.
- **Order:** Pod Security admission runs before Kyverno, so a pod that breaks both is refused with the Pod Security message.
- **"Explicit limits" bites earlier than planned:** Kyverno checks Deployments, Jobs and CronJobs themselves, before the LimitRange fills in their pods, so a Deployment without resources is refused in the cluster too, not only in CI. The LimitRange stays the backstop for bare pods.
- **Exclusions:** the system namespaces and the Argo CD and Kyverno namespaces are excluded by name, so any new namespace is covered by default; the exclusion is proven on the cluster, because the Kyverno CLI cannot test it.
