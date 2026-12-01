# Module: network

A VPC across 2–3 Availability Zones with public and private subnets.

- Public subnets route to an internet gateway; private subnets have **no internet route** (no NAT gateway, by design).
- No public IPs assigned automatically (`map_public_ip_on_launch = false`).
- The default security group is locked down (all rules removed).
- Uses only no-cost resources.

| Input | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | (required) | Name prefix, e.g. `olaolu-dev` |
| `cidr_block` | string | (required) | VPC range, e.g. `10.10.0.0/16` |
| `az_count` | number | `2` | Availability Zones (2–3) |

Outputs: `vpc_id`, `vpc_cidr_block`, `availability_zones`, `public_subnet_ids`, `private_subnet_ids`.