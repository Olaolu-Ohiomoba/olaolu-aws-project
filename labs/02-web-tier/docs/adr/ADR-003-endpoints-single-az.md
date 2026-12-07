# ADR-003: Interface endpoints in one Availability Zone (lab limitation)

- **Status:** Accepted (lab only; production would differ)
- **Date:** 2026-12-07
- **Lab:** 2 (highly available, self-healing web tier)

## Context

An interface endpoint places a network interface in each subnet you choose and bills **$0.01 per hour per Availability Zone** (AWS Price List API, us-east-2, checked 2026-12-07). The lab needs three (`ssm`, `ssmmessages`, `ec2messages`; see [ADR-002](ADR-002-no-nat-gateway.md)).

- Two AZs: 3 × 2 × $0.01 = **$0.06 per hour**.
- One AZ: 3 × 1 × $0.01 = **$0.03 per hour**, about a quarter of the lab's whole running cost.

Servers in the other AZ can still use an endpoint in one AZ: the endpoint's private DNS name resolves to its interface, and traffic crosses AZs inside the VPC.

## Decision

Create the three interface endpoints in **one** private subnet (one AZ).

## Consequences

- Positive: halves the endpoint cost.
- Negative, and stated plainly as a **known limitation**: if that AZ fails, Session Manager stops working for all servers. **Serving traffic is not affected**: the load balancer and the Auto Scaling group keep running in the healthy AZ, because they don't depend on the endpoints. Only administrative access is lost.
- Cross-AZ traffic to the endpoint is billed as data transfer between AZs; at lab volumes this is negligible.
- **In production:** place interface endpoints in every AZ that runs servers.

## Alternatives considered

1. **Two AZs.** The production choice; rejected here only on cost.
2. **No endpoints (no Session Manager).** Rejected: removes the lab's only administrative access path, short of opening SSH.
