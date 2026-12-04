# Cost log

Actual spend for labs that create billable resources. All labs run on an AWS Free plan account (promotional credit) unless noted. Each lab's README has a **Cost by design** section: its guardrails, the costs it avoids, and its actual spend.

| Lab | Billable resources | Actual spend | Notes |
| --- | --- | --- | --- |
| 1: Terraform foundation and keyless CI/CD | None that bill by the hour: S3 state and log buckets (KB-sized), one CloudTrail trail (management events, first copy), VPCs without NAT gateways or public IPv4 | Within the Free plan credit (Cost Explorer, December 2026) | Resources kept between sessions on purpose; see [Lab 1, section 11](../labs/01-foundation/README.md#11-cost-by-design) |

Labs 2 onward add one row per working session: date, resources created, actual spend from Cost Explorer, and confirmation that everything billable was destroyed.
