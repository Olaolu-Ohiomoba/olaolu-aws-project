# Module: github-oidc

Lets GitHub Actions workflows get **temporary** AWS credentials through OpenID Connect (OIDC), so no AWS access keys are stored in GitHub.

## What it creates

| Resource | Purpose |
| --- | --- |
| `aws_iam_openid_connect_provider.github` | Trusts tokens signed by GitHub Actions (`token.actions.githubusercontent.com`) for AWS STS |
| `aws_iam_role.this[*]` | One role per entry in `roles`, each trusting only the listed `sub` values |
| `aws_iam_role_policy_attachment.managed[*]` | Optional AWS managed policies per role |
| `aws_iam_role_policy.inline[*]` | Optional inline policy per role |

## Inputs

| Name | Type | Description |
| --- | --- | --- |
| `github_repository` | string | `owner/repo` allowed to use the roles |
| `roles` | map(object) | Key = role name. `description`, `subjects` (required); `managed_policy_arns`, `inline_policy_json` (optional) |
| `github_owner_id` | number (optional) | Numeric owner ID. Set with `github_repository_id` for repositories using GitHub's immutable OIDC subject format |
| `github_repository_id` | number (optional) | Numeric repository ID. Set both or neither |

`subjects` is what follows `repo:<owner>/<repo>:` in the token's `sub` claim, for example `pull_request`, `ref:refs/heads/main` or `environment:prod`.
## Subject formats

GitHub uses two `sub` formats. Match the one your repository actually sends; decode a real token to check.

| Format | Example | When |
| --- | --- | --- |
| Classic | `repo:owner/repo:pull_request` | Repositories created before GitHub's mid-2026 change (unless opted in) |
| Immutable | `repo:owner@123/repo@456:pull_request` | Repositories created, renamed or transferred after the change |

Set `github_owner_id` and `github_repository_id` to use the immutable format. IDs are never reused, so a deleted or renamed repository's name can't be claimed by someone else to assume these roles.
## Outputs

`provider_arn`, `role_arns` (map of role name to ARN).

## Security notes

- Trust uses `StringEquals` on both `aud` (`sts.amazonaws.com`) and `sub`: exact matches only.
- Wildcards (`*`) in `subjects` are rejected by input validation, because a wildcard `sub` is a common misconfiguration that lets other repositories or branches assume the role.
- An AWS account can have only one OIDC provider per URL. Create it once per account.
- The roles' permissions should be managed from a root that the pipeline itself cannot apply, so a pull request can't widen its own access.

## Example

```hcl
module "github_oidc" {
  source            = "../../../modules/github-oidc"
  github_repository = "Olaolu-Ohiomoba/olaolu-aws-project"
  roles = {
    "olaolu-gha-plan" = {
      description = "Read-only Terraform plan from pull requests"
      subjects    = ["pull_request"]
      # Prefer a scoped inline policy (Lab 1 Phase 8A) over a broad managed one such as
      # ReadOnlyAccess; managed_policy_arns is still supported.
      inline_policy_json = data.aws_iam_policy_document.plan_permissions.json
    }
  }
}
```