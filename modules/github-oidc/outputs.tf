output "provider_arn" {
  description = "ARN of the GitHub OIDC provider."
  value       = aws_iam_openid_connect_provider.github.arn
}

output "role_arns" {
  description = "Map of role name to role ARN."
  value       = { for name, r in aws_iam_role.this : name => r.arn }
}