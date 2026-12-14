# Lab 6 Phase 5: the cost janitor, REPORT-ONLY (ADR-003, decisions P5-1..P5-8).
#
#   EventBridge Scheduler (daily) --invoke--> Lambda (python3.15, arm64, DRY_RUN=true)
#        Lambda --read--> EC2, CloudWatch Logs, Tagging API   (no write permission at all)
#        Lambda --publish--> SNS topic --email--> report recipient (confirm the subscription!)
#        Lambda --logs--> its own log group (14-day retention)
#
# The function's role can only READ. Clean-up permissions (delete volume, release address,
# set retention, add the janitor:flagged tag) arrive in Phase 6, each limited to
# Environment=dev and proven with the IAM policy simulator first.

data "aws_caller_identity" "current" {}

locals {
  name       = "olaolu-aws-project-cost-janitor"
  account_id = data.aws_caller_identity.current.account_id
}

# ---------------- logs ----------------

resource "aws_cloudwatch_log_group" "janitor" {
  name              = "/aws/lambda/${local.name}"
  retention_in_days = 14 # decision D6: the janitor must not create the waste it reports
  #checkov:skip=CKV_AWS_158:AWS-owned encryption of CloudWatch Logs is enough for a lab report with no secrets; a KMS key costs $1/month
  #checkov:skip=CKV_AWS_338:14 days is deliberate (D6): this is a daily report, not an audit record (CloudTrail keeps those)
}

# ---------------- report delivery ----------------

resource "aws_sns_topic" "report" {
  name              = local.name
  kms_master_key_id = "alias/aws/sns" # AWS-managed key: encrypted at rest, no key cost
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.report.arn
  protocol  = "email"
  endpoint  = var.report_email # pending until the recipient clicks the confirmation link (48 h)
}

# ---------------- function role: read-only ----------------

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "janitor" {
  name               = local.name
  description        = "Lab 6 cost janitor (report-only): read EC2/Logs/tags, publish the report"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "janitor" {
  statement {
    sid = "ReadWasteCandidates"
    # Describe/List calls have no resource-level permissions: AWS requires "*".
    # Limited to this Region; read-only.
    actions = [
      "ec2:DescribeVolumes",
      "ec2:DescribeAddresses",
      "ec2:DescribeInstances",
      "ec2:DescribeSnapshots",
      "ec2:DescribeImages",
      "logs:DescribeLogGroups",
      "tag:GetResources",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "ReadLogGroupTags"
    actions   = ["logs:ListTagsForResource"]
    resources = ["arn:aws:logs:${var.region}:${local.account_id}:log-group:*"]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.janitor.arn}:*"]
  }

  statement {
    sid       = "PublishReport"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.report.arn]
  }
}

resource "aws_iam_role_policy" "janitor" {
  name   = "report-only"
  role   = aws_iam_role.janitor.id
  policy = data.aws_iam_policy_document.janitor.json
}

# ---------------- the function ----------------

resource "aws_lambda_function" "janitor" {
  function_name    = local.name
  description      = "Lab 6 cost janitor: daily waste + tag report, REPORT-ONLY (Phase 5)"
  role             = aws_iam_role.janitor.arn
  runtime          = "python3.15"
  architectures    = ["arm64"]
  handler          = "janitor.handler"
  filename         = var.package_path
  source_code_hash = filebase64sha256(var.package_path)
  timeout          = 120
  memory_size      = 256

  environment {
    variables = {
      DRY_RUN   = "true" # the code refuses any other value in Phase 5
      TOPIC_ARN = aws_sns_topic.report.arn
    }
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.janitor.name
  }

  depends_on = [aws_iam_role_policy.janitor, aws_cloudwatch_log_group.janitor]

  #checkov:skip=CKV_AWS_50:X-Ray tracing adds cost and nothing a once-a-day report needs
  #checkov:skip=CKV_AWS_116:no dead-letter queue: the scheduler invokes it; a failed run shows as an error in its logs and the next day's run retries
  #checkov:skip=CKV_AWS_117:not in a VPC on purpose: the account has no NAT gateway, and the function only calls AWS APIs
  #checkov:skip=CKV_AWS_173:environment variables hold no secrets (a flag and a topic ARN); a KMS key costs $1/month
  #checkov:skip=CKV_AWS_272:code signing needs a signing profile; the package is built from reviewed, pinned code (build.py)
  #checkov:skip=CKV_AWS_115:reserved concurrency would take capacity from this new account's small shared pool; the scheduler calls it once a day
}

# ---------------- daily schedule ----------------

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  description        = "Lets EventBridge Scheduler invoke the Lab 6 cost janitor (and nothing else)"
  assume_role_policy = data.aws_iam_policy_document.scheduler_trust.json
}

resource "aws_iam_role_policy" "scheduler" {
  name = "invoke-janitor"
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeJanitorOnly"
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.janitor.arn # the docs example uses "*"; scoped here
    }]
  })
}

resource "aws_scheduler_schedule" "daily" {
  name                = local.name
  description         = "Daily cost janitor report (Lab 6)"
  schedule_expression = var.schedule
  # Schedules take no tags in this provider; they are listed in the README inventory instead.

  #checkov:skip=CKV_AWS_297:the schedule holds only a function ARN and a role ARN, no data; a customer-managed KMS key costs $1/month (AWS-owned encryption still applies)

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.janitor.arn
    role_arn = aws_iam_role.scheduler.arn
    retry_policy {
      maximum_retry_attempts = 1
    }
  }
}
