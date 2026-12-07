# ADR-002: No NAT gateway; servers reach AWS through VPC endpoints only

- **Status:** Accepted
- **Date:** 2026-12-07
- **Lab:** 2 (highly available, self-healing web tier)

## Context

The app servers run in private subnets with no public IP. A server in a private subnet can reach the internet only through a NAT gateway, which costs $0.045 per hour plus $0.045 per GB processed in us-east-2 (AWS Price List API, checked 2026-12-04). NAT gateways are excluded by this portfolio's cost rules.

The servers still need two things from AWS:
1. **Systems Manager**, so administrators can use Session Manager instead of SSH.
2. **Amazon S3**, which Systems Manager uses to update the SSM Agent ([AWS docs](https://docs.aws.amazon.com/systems-manager/latest/userguide/setup-create-vpc.html)).

## Decision

- **Bake everything into the image.** Packer and Ansible install the app and its configuration at build time. The app uses only the Python standard library, so nothing is downloaded when a server starts.
- **S3 gateway endpoint** (no charge) on the private route tables.
- **Interface endpoints** for `ssm`, `ssmmessages` and `ec2messages` ($0.01 per hour each per Availability Zone), the three AWS lists for Systems Manager in a VPC without internet access ([AWS docs](https://docs.aws.amazon.com/systems-manager/latest/userguide/setup-create-vpc.html), checked 2026-12-07). AWS notes that SSM Agent 3.3.40.0 and later uses `ssmmessages` instead of `ec2messages` whenever available; whether `ec2messages` can be dropped is a possible test, not an assumption. Placement: see [ADR-003](ADR-003-endpoints-single-az.md).
- No route to the internet from the private subnets.

## Consequences

- Positive: no NAT cost; servers have no path to the internet, so malware on a server cannot call out to arbitrary hosts. This is a stronger security posture, not only a cheaper one.
- Negative: servers cannot install packages or patches while running. Patching means **building a new image and rolling it out** (instance refresh). That is the immutable-infrastructure pattern the lab is meant to show.
- Each additional AWS service the servers call (for example CloudWatch Logs for the optional agent in Phase 6) needs its own interface endpoint and adds cost.

## Alternatives considered

1. **NAT gateway.** Rejected on cost.
2. **Servers in public subnets with public IPs.** Rejected: it exposes servers directly and contradicts the lab's security goal (public IPv4 also costs $0.005 per hour each).
3. **A self-managed NAT instance.** Rejected: one more server to patch and keep available, which is the very problem the lab sets out to remove.
