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

`subjects` is what follows `repo:<owner>/<repo>:` in the token's `sub` claim, for example `pull_request`, `ref:refs/heads/main` or `environment:prod`.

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
      description         = "Read-only Terraform plan from pull requests"
      subjects            = ["pull_request"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
    }
  }
}
```