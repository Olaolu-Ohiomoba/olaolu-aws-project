# Instance role for the web servers: only what the SSM Agent needs for
# Session Manager (decision 4A-1: the same 11 actions proven in the Phase 3
# build, narrower than the AWS managed AmazonSSMManagedInstanceCore).

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "ssm_agent" {
  # Registers the instance with Systems Manager: limited to EC2 instances in
  # this account and Region (the action supports the ec2 "instance" resource).
  statement {
    sid       = "RegisterInstance"
    actions   = ["ssm:UpdateInstanceInformation"]
    resources = ["arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*"]
  }

  # The session channels. AWS's Service Authorization Reference lists no
  # resource type for the ssmmessages Create/Open channel actions (only a
  # per-session one for OpenDataChannel, created on the fly), so "*" is needed.
  # ec2messages resource types: not confirmed (reference page did not load,
  # 2026-12-08); same pattern as AWS's managed policy.
  statement {
    sid = "SessionChannels"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
      "ec2messages:AcknowledgeMessage",
      "ec2messages:DeleteMessage",
      "ec2messages:FailMessage",
      "ec2messages:GetEndpoint",
      "ec2messages:GetMessages",
      "ec2messages:SendReply",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "web" {
  name               = "olaolu-dev-web-instance"
  description        = "Lab 2 web servers: Session Manager agent only"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy" "web_ssm_agent" {
  name   = "ssm-agent-minimum"
  role   = aws_iam_role.web.id
  policy = data.aws_iam_policy_document.ssm_agent.json
}

resource "aws_iam_instance_profile" "web" {
  name = "olaolu-dev-web-instance"
  role = aws_iam_role.web.name
}
