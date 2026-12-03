# Cost log

Every working session, with actual AWS cost. All labs run on an AWS Free plan account (promotional credit) unless noted.

| Date | Lab / phase | Hours (approx.) | Billable resources created | Actual cost | Notes |
| --- | --- | --- | --- | --- | --- |
| 2026-11-29 | Lab 1 / Phase 1: secure the account | [add] | None | $0.00 | Budget alert created ($10/month) |
| 2026-11-29 to 2026-11-30 | Lab 1 / Phase 2: workstation setup | [add] | None | $0.00 | Local tools only |
| 2026-11-30 | Lab 1 / Phase 3: Terraform remote state | [add] | S3 state bucket (kept; shared) | Est. < $0.01 | Check Cost Explorer next day for actual |
| 2026-11-30 to 2026-12-01 | Lab 1 / Phase 4: modules, dev/prod networks, account baseline | [add] | 2 VPCs (no-charge components), CloudTrail trail + log bucket | Est. < $0.10/month | No NAT gateway, no public IPv4; check Cost Explorer for actual |
| 2026-12-01 | Lab 1 / Phase 5: keyless CI identity (GitHub OIDC) | [add] | IAM OIDC provider + 2 roles (no charge) | $0.00 | GitHub Actions minutes within free allowance |
| 2026-12-02 to 2026-12-03 | Lab 1 / Phase 6: CI/CD pipelines, security gates, docs | [add] | None new (tags added to existing VPC resources; one lifecycle rule on the trail bucket) | Est. $0.00 | Public repository: standard GitHub-hosted runners free; a few S3 state/lock requests. Check Cost Explorer for actual |
| 2026-12-03 | Lab 1 / Phase 7: drift detection, failure drills, dev rebuild, docs | [add] | None new (drill DHCP options set never created; dev network destroyed and rebuilt, no-charge components) | Est. $0.00 | Daily drift run on a public repository (free); a few more CloudTrail events and S3 requests. Check Cost Explorer for actual |
