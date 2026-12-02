# The S3 bucket that stores Terraform state for the whole project.
resource "aws_s3_bucket" "tfstate" {
  # Accepted risks (Checkov), owner Olu, recorded in the Lab 1 README (6E):
  #checkov:skip=CKV_AWS_145: SSE-S3 (AES-256) instead of a customer-managed KMS key; KMS adds cost with no lab benefit yet. Review in Lab 5.
  #checkov:skip=CKV_AWS_144: Cross-Region replication is impossible on this single-Region project account; versioning protects against deletion. Review in Lab 7 (DR).
  #checkov:skip=CKV_AWS_18: No S3 server access logging (would need another log bucket); CloudTrail records management events. Review in Lab 4.
  #checkov:skip=CKV2_AWS_62: Event notifications not needed; nothing consumes them. Not a security gap.
  bucket = var.state_bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

# Disable ACLs: the bucket owner owns every object.
resource "aws_s3_bucket_ownership_controls" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Block every form of public access.
resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Keep every previous version of the state file.
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Encrypt everything at rest with S3-managed keys (no extra cost).
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Delete old state versions after 90 days and clean up failed uploads.
resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.tfstate]
}

# Policy: refuse any request that isn't encrypted in transit (HTTPS/TLS).
data "aws_iam_policy_document" "tfstate" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.tfstate.arn,
      "${aws_s3_bucket.tfstate.arn}/*",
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

resource "aws_s3_bucket_policy" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  policy = data.aws_iam_policy_document.tfstate.json

  depends_on = [aws_s3_bucket_public_access_block.tfstate]
}