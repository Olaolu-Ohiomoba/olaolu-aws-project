# Cost log

Actual spend for labs that create billable resources. All labs run on an AWS Free plan account (promotional credit) unless noted. Each lab's README has a **Cost by design** section: its guardrails, the costs it avoids, and its actual spend.

| Lab | Billable resources | Actual spend | Notes |
| --- | --- | --- | --- |
| 1: Terraform foundation and keyless CI/CD | None that bill by the hour: S3 state and log buckets (KB-sized), one CloudTrail trail (management events, first copy), VPCs without NAT gateways or public IPv4 | Within the Free plan credit (Cost Explorer, December 2026) | Resources kept between sessions on purpose; see [Lab 1, section 11](../labs/01-foundation/README.md#11-cost-by-design) |

Labs 2 onward add one row per working session: date, resources created, actual spend from Cost Explorer, and confirmation that everything billable was destroyed.

## Lab 2: Highly available, self-healing web tier

| Date | Session | Resources created | Actual spend | Destroyed and verified |
| --- | --- | --- | --- | --- |
| 2026-12-08 | Phase 3: first golden-image build (Packer) | Temporary build server (t4g.small, temporary public IPv4, 8 GB gp3) for about 8.5 minutes; AMI `olaolu-web-20261208-094830` with its 8 GB encrypted snapshot (kept) | Within the Free plan credit; Cost Explorer check pending (next day). Estimate: build under $0.01; snapshot up to about $0.40/month while kept | Build resources: yes, Packer deleted them and a check found 0 left ([p3-04](../labs/02-web-tier/evidence/p3-04-build-cleanup-and-ami.txt)). AMI and snapshot kept on purpose until Lab 2 wrap-up (Phase 7) |
| 2026-12-08 | Phase 4: first web-tier session (Terraform, from the laptop) | Application Load Balancer, target group and listener; Auto Scaling group with 2 × t4g.small (8 GB gp3 each, no public IP) in 2 AZs; 3 interface endpoints (ssm, ssmmessages, ec2messages) in 1 AZ + S3 gateway endpoint; security groups; IAM role. Up about 32 minutes (22:10–22:42 UTC) | Within the Free plan credit; Cost Explorer check pending (next day). Estimate: about $0.10 or less (interface endpoints and the load balancer bill a partial hour as a full hour) | Yes: `terraform destroy` removed all 21 resources; a check at 22:46 UTC found 0 left ([p4-12](../labs/02-web-tier/evidence/p4-12-destroy-and-leftover-check.txt)) |
| 2026-12-09 | Phase 5: session A (load test and drills, from the laptop) | Same web tier plus a target-tracking scaling policy, a CloudWatch alarm and detailed monitoring; 2 × t4g.small, 4 for the last 18 minutes (scale-out drill); 2 replacement servers launched by drills 1 and 2. Up about 1 h 21 min (11:25–12:46 UTC) | Within the Free plan credit; Cost Explorer check pending (next day). Estimate: about $0.20 or less (load balancer and interface endpoints bill a started hour as a full hour) | Yes: `terraform destroy` removed all 23 resources; a check at 12:55 UTC found 0 left, including CloudWatch alarms and scaling policies ([p5-09](../labs/02-web-tier/evidence/p5-09-destroy-and-leftover-check.txt)) |
