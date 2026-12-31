# ADR-003: Least-privilege access for people; Argo CD is the only routine writer; admin is break-glass

- **Status:** Accepted
- **Date:** 2026-12-18
- **Lab:** 3 (Kubernetes platform: resource limits, autoscaling and GitOps)

## Context

GitOps (ADR-002) only makes Git the way to change the cluster if people cannot easily change it another way. kind writes a kubeconfig whose client certificate has full cluster-admin rights; using it every day would let any `kubectl edit` bypass Git.

Kubernetes has no user accounts of its own. A person is identified by what the API server trusts, for example a client certificate signed by the cluster's certificate authority. The Certificates API can sign such certificates: the signer `kubernetes.io/kube-apiserver-client` issues client certificates the API server honours, a request is never approved automatically, and its lifetime can be set (`expirationSeconds`, minimum 600 seconds) ([Kubernetes docs](https://kubernetes.io/docs/reference/access-authn-authz/certificate-signing-requests/), checked 2026-12-18). Kubernetes RBAC then grants rights to that user or to its groups.

The owner of this portfolio works in identity and access management; identity runs through every lab.

## Decision

| Identity | How it is created | Rights |
| --- | --- | --- |
| `kind-admin` (the kubeconfig kind writes) | Automatically by kind | cluster-admin; **break-glass only**: used for bootstrap, approving certificate requests and emergencies |
| `olu-viewer` (daily use) | Client certificate requested through the Certificates API, approved by the admin, short lifetime, group `platform-viewers` | Cluster-wide read-only (the built-in `view` role: no Secrets), no `exec`, no changes |
| Team members (`team-web`, `team-batch`) | Group in the client certificate, bound in their own namespace | Read-only in their own namespace only |
| Argo CD | Its own service accounts | The only identity that changes the cluster routinely |

- Proven by a `kubectl auth can-i` matrix (expected allow and deny for each identity) and a drill: a manual change attempted as `olu-viewer` is denied; one made with break-glass access is reverted by Argo CD's self-heal.
- **Accepted risk:** the admin kubeconfig still exists on the laptop and cannot be removed on kind. Owner: Olaolu Ohiomoba. Compensating controls: used only for listed tasks; every cluster is deleted at the end of the session (ADR-001); changes made with it are undone by self-heal. End date: end of Lab 3; on EKS (optional phase), admin access would come from IAM instead.
- How the API server maps the certificate's organisation field to groups is confirmed in the RBAC phase (Phase 6) before it is relied on.

## Consequences

- Positive: daily work cannot change the cluster by accident; access is visible as code (Roles and RoleBindings in Git); the setup shows how human identity works in Kubernetes, which maps to IAM-based access on EKS.
- Negative: a client certificate cannot be revoked before it expires, so lifetimes stay short; renewing it is a manual step each session.

## Alternatives considered

1. **Use the admin kubeconfig every day.** Rejected: makes GitOps optional and least privilege impossible to show.
2. **Service-account tokens for people.** Rejected: service accounts are meant for workloads; using them for people hides who did what.
3. **An external identity provider (OpenID Connect) for the cluster.** Not chosen for now: realistic, but needs an identity provider and API server flags on kind; noted as a future improvement (Lab 5 covers federation).

## Phase 6 note (2026-12-31)

Built as decided ([README Phase 6](../../README.md#phase-6-rbac-autoscaling-and-the-main-drills)), with three findings: (1) the certificate's common name becomes the user and its organisation field the group, as documented, now proven on the cluster (`kubectl auth whoami`); (2) kind's admin user is in the group `kubeadm:cluster-admins`, not `system:masters`, and the issuing script refuses both kinds of name; (3) Kubernetes cannot revoke a client certificate, so lifetimes are 1 hour in tests and at most 12 hours. The rules are applied by the Argo CD app `access`, so a deleted binding comes back (0.51 s in the drill). Team access exists for `team-web` and `team-batch`; `load-test` has no human group. Break-glass use in Phase 6: approving certificate requests, the drills' manual changes, starting the load-test Jobs and one Argo CD refresh; the accepted risk and its end date are unchanged.
