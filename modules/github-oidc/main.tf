locals {
  owner = split("/", var.github_repository)[0]
  repo  = split("/", var.github_repository)[1]

  # Immutable format when IDs are given (repos created or renamed after mid-2026); classic format otherwise.
  sub_prefix = (var.github_owner_id == null
    ? "repo:${var.github_repository}"
  : "repo:${local.owner}@${var.github_owner_id}/${local.repo}@${var.github_repository_id}")
}

# Trust tokens signed by GitHub Actions, issued for AWS STS.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# One trust policy per role: only this repo, only the listed subjects, exact match.
data "aws_iam_policy_document" "trust" {
  for_each = var.roles

  statement {
    sid     = "GitHubActionsOIDC"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for s in each.value.subjects : "${local.sub_prefix}:${s}"]
    }
  }
}

resource "aws_iam_role" "this" {
  for_each = var.roles

  name                 = each.key
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}

locals {
  managed_attachments = {
    for pair in flatten([
      for role, cfg in var.roles : [
        for arn in cfg.managed_policy_arns : { role = role, arn = arn }
      ]
    ]) : "${pair.role}|${pair.arn}" => pair
  }
}

resource "aws_iam_role_policy_attachment" "managed" {
  for_each = local.managed_attachments

  role       = aws_iam_role.this[each.value.role].name
  policy_arn = each.value.arn
}

resource "aws_iam_role_policy" "inline" {
  for_each = { for role, cfg in var.roles : role => cfg if cfg.inline_policy_json != null }

  name   = "${each.key}-inline"
  role   = aws_iam_role.this[each.key].id
  policy = each.value.inline_policy_json
}