locals {
  state_bucket = "olaolu-aws-project-tfstate-afbd78"
  region       = "us-east-2"
  # State files the pipeline may touch: dev and prod networks only.
  pipeline_state_keys = ["dev/terraform.tfstate", "prod/terraform.tfstate"]
}

# Plan role: lets the plan role take and release Terraform's state lock (nothing else is writable).
data "aws_iam_policy_document" "plan_state_lock" {
  statement {
    sid       = "TerraformStateLockOnly"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.state_bucket}/*.tflock"]
  }
}

# Apply role: least privilege for the network module in dev and prod.
data "aws_iam_policy_document" "apply_permissions" {
  statement {
    sid = "ManageVpcNetworking"
    actions = [
      "ec2:CreateVpc", "ec2:DeleteVpc", "ec2:ModifyVpcAttribute",
      "ec2:CreateSubnet", "ec2:DeleteSubnet", "ec2:ModifySubnetAttribute",
      "ec2:CreateInternetGateway", "ec2:DeleteInternetGateway",
      "ec2:AttachInternetGateway", "ec2:DetachInternetGateway",
      "ec2:CreateRouteTable", "ec2:DeleteRouteTable",
      "ec2:AssociateRouteTable", "ec2:DisassociateRouteTable", "ec2:ReplaceRouteTableAssociation",
      "ec2:CreateRoute", "ec2:DeleteRoute", "ec2:ReplaceRoute",
      # Revoke only: the network module manages the default security group with no rules,
      # so the pipeline may remove rules (e.g. drift added in the console) but never add them.
      # Authorize* was removed in Phase 7A (known gap found in 6F). Add it back, scoped with
      # resource conditions, only when a lab needs workload security groups.
      "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress",
      "ec2:CreateTags", "ec2:DeleteTags",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  statement {
    sid       = "ReadEc2"
    actions   = ["ec2:Describe*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.state_bucket}"]
  }

  statement {
    sid       = "ReadWritePipelineState"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = [for k in local.pipeline_state_keys : "arn:aws:s3:::${local.state_bucket}/${k}"]
  }

  statement {
    sid       = "PipelineStateLocks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for k in local.pipeline_state_keys : "arn:aws:s3:::${local.state_bucket}/${k}.tflock"]
  }
}

module "github_oidc" {
  source               = "../../../modules/github-oidc"
  github_repository    = "Olaolu-Ohiomoba/olaolu-aws-project"
  github_owner_id      = 363023321
  github_repository_id = 1477762107

  roles = {
    "olaolu-gha-plan" = {
      description = "GitHub Actions: read-only terraform plan from pull requests and the drift check"
      # environment:drift = the scheduled drift-detection workflow (Phase 7B). The GitHub
      # environment allows deployments from main only, so only merged workflow code gets this token.
      subjects            = ["pull_request", "environment:drift"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
      inline_policy_json  = data.aws_iam_policy_document.plan_state_lock.json
    }
    "olaolu-gha-apply" = {
      description        = "GitHub Actions: terraform apply for dev/prod networks from approved environments"
      subjects           = ["environment:dev", "environment:prod"]
      inline_policy_json = data.aws_iam_policy_document.apply_permissions.json
    }
  }
}