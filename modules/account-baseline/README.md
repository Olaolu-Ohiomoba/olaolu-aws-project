# Module: account-baseline

Account-wide security settings (one per AWS account):

- EBS encryption by default
- S3 account-level Block Public Access (all four settings)
- CloudTrail trail with log file validation, writing to a hardened S3 bucket (Block Public Access, BucketOwnerEnforced, versioning, SSE-S3, TLS-only, least-privilege service access with `aws:SourceArn`, lifecycle expiry)

The account number is looked up at run time, never hard-coded.

| Input | Type | Default | Description |
| --- | --- | --- | --- |
| `trail_name` | string | (required) | CloudTrail trail name |
| `trail_bucket_name` | string | (required) | Globally unique log bucket name |
| `log_retention_days` | number | `365` | Log retention (minimum 90) |

Outputs: `trail_arn`, `trail_bucket_name`.

Known limitation: single-Region trail (this account type doesn't support multi-Region trails).