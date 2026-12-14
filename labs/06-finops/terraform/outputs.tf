output "function_name" {
  value       = aws_lambda_function.janitor.function_name
  description = "Run on demand: aws lambda invoke --function-name <this> out.json"
}

output "log_group" {
  value       = aws_cloudwatch_log_group.janitor.name
  description = "Where each run's report lines are logged (14-day retention)."
}

output "subscription_status" {
  value       = aws_sns_topic_subscription.email.pending_confirmation ? "PENDING: click the link in the AWS confirmation email (expires after 48 h)" : "confirmed"
  description = "Whether the report email subscription has been confirmed."
}
