data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  trail_arn  = "arn:${data.aws_partition.current.partition}:cloudtrail:${data.aws_region.current.region}:${local.account_id}:trail/${var.trail_name}"
}

# ---------- Account-wide guardrails ----------

# Every new EBS volume (server disk) in this Region is encrypted automatically.
resource "aws_ebs_encryption_by_default" "this" {
  enabled = true
}

# No bucket in the account can be made public, whatever its own settings say.
resource "aws_s3_account_public_access_block" "this" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- CloudTrail log bucket ----------

resource "aws_s3_bucket" "trail" {
  # Accepted risks (Checkov), owner Olu, recorded in the Lab 1 README (6E):
  #checkov:skip=CKV_AWS_145: SSE-S3 (AES-256) instead of a customer-managed KMS key; KMS adds cost with no lab benefit yet. Review in Lab 5.
  #checkov:skip=CKV_AWS_144: Cross-Region replication is impossible on this single-Region project account. Review in Lab 7 (DR).
  #checkov:skip=CKV_AWS_18: No S3 server access logging (would need another log bucket); CloudTrail records management events. Review in Lab 4.
  #checkov:skip=CKV2_AWS_62: Event notifications not needed; nothing consumes them. Not a security gap.
  bucket = var.trail_bucket_name
}

resource "aws_s3_bucket_ownership_controls" "trail" {
  bucket = aws_s3_bucket.trail.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "trail" {
  bucket = aws_s3_bucket.trail.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "trail" {
  bucket = aws_s3_bucket.trail.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id

  rule {
    id     = "expire-audit-logs"
    status = "Enabled"

    filter {}

    expiration {
      days = var.log_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    # Clean up uploads that never finished (they'd otherwise be billed forever). CKV_AWS_300.
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.trail]
}

# Allow ONLY this account's trail to write logs; deny any non-TLS access.
data "aws_iam_policy_document" "trail" {
  statement {
    sid       = "AWSCloudTrailAclCheck"
    effect    = "Allow"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.trail.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid       = "AWSCloudTrailWrite"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.trail.arn}/AWSLogs/${local.account_id}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.trail.arn,
      "${aws_s3_bucket.trail.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "trail" {
  bucket = aws_s3_bucket.trail.id
  policy = data.aws_iam_policy_document.trail.json

  depends_on = [aws_s3_bucket_public_access_block.trail]
}

# ---------- The trail ----------

resource "aws_cloudtrail" "this" {
  # Accepted risks (Checkov), owner Olu, recorded in the Lab 1 README (6E):
  #checkov:skip=CKV_AWS_67: This project account is fixed to us-east-2 and does not support multi-Region trails (documented deviation). Review at the Lab 5/7 account decision.
  #checkov:skip=CKV_AWS_35: Log files use SSE-S3 instead of a customer-managed KMS key (cost); integrity is covered by log file validation. Review in Lab 5.
  #checkov:skip=CKV2_AWS_10: No CloudWatch Logs delivery yet (ingestion cost); alerting is built in Lab 4. Review in Lab 4.
  #checkov:skip=CKV_AWS_252: No SNS topic for log delivery notifications; nothing subscribes. Alerting is built in Lab 4.
  name                          = var.trail_name
  s3_bucket_name                = aws_s3_bucket.trail.id
  is_multi_region_trail         = false # this account type doesn't support multi-Region
  include_global_service_events = true
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.trail]
}