output "trail_arn" {
  value = module.baseline.trail_arn
}

output "trail_bucket_name" {
  value = module.baseline.trail_bucket_name
}

output "budget_name" {
  value = aws_budgets_budget.monthly.name
}