locals {
  state_bucket = "olaolu-aws-project-tfstate-afbd78"
  region       = "us-east-2"
  # State files the pipeline may touch: dev and prod networks only.
  pipeline_state_keys = ["dev/terraform.tfstate", "prod/terraform.tfstate"]
  # The plan role also plans Lab 2 in PRs (read-only). Lab 2 is applied from the laptop
  # only (ADR-001), so the apply role never gets this key.
  plan_state_keys = concat(local.pipeline_state_keys, ["lab2/dev/terraform.tfstate"])
}

# Plan role: exactly what a dev/prod network plan and the drift check read (Phase 8A).
# Replaced the AWS-managed ReadOnlyAccess policy. The EC2 list is the set of calls the role
# actually made, taken from CloudTrail (p8-01). A future module that reads more fails in the
# PR plan with UnauthorizedOperation naming the action, which is then added here on purpose.
data "aws_iam_policy_document" "plan_permissions" {
  statement {
    sid = "ReadNetwork"
    actions = [
      "ec2:DescribeAvailabilityZones", "ec2:DescribeInternetGateways", "ec2:DescribeNetworkAcls",
      "ec2:DescribeRouteTables", "ec2:DescribeSecurityGroups", "ec2:DescribeSubnets",
      "ec2:DescribeVpcAttribute", "ec2:DescribeVpcs",
    ]
    resources = ["*"] # EC2 Describe actions don't support resource-level permissions
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # Lab 2 plan lookups (Phase 4E, from CloudTrail of the Lab 2 plans): the golden-image
  # lookup calls DescribeImages, and the AWS provider's aws_ami data source also calls
  # GetInstanceUefiData (with the image ID; AWS answers "malformed instance ID").
  statement {
    sid       = "ReadLab2Lookups"
    actions   = ["ec2:DescribeImages", "ec2:GetInstanceUefiData"]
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

  # Read-only on the pipeline state files and Lab 2's: not account/, bootstrap/ or ci-identity/.
  statement {
    sid       = "ReadPipelineState"
    actions   = ["s3:GetObject"]
    resources = [for k in local.plan_state_keys : "arn:aws:s3:::${local.state_bucket}/${k}"]
  }

  # Take, read and release only those state locks (was every *.tflock in the bucket).
  statement {
    sid       = "PipelineStateLocks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for k in local.plan_state_keys : "arn:aws:s3:::${local.state_bucket}/${k}.tflock"]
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
      subjects = ["pull_request", "environment:drift"]
      # No managed policy: ReadOnlyAccess removed in Phase 8A (accepted risk closed).
      inline_policy_json = data.aws_iam_policy_document.plan_permissions.json
    }
    "olaolu-gha-apply" = {
      description        = "GitHub Actions: terraform apply for dev/prod networks from approved environments"
      subjects           = ["environment:dev", "environment:prod"]
      inline_policy_json = data.aws_iam_policy_document.apply_permissions.json
    }
  }
}