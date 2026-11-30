output "state_bucket_name" {
  description = "Name of the Terraform state bucket (used in the backend config)."
  value       = aws_s3_bucket.tfstate.bucket
}

output "state_bucket_arn" {
  description = "ARN of the Terraform state bucket."
  value       = aws_s3_bucket.tfstate.arn
}

output "region" {
  description = "Region of the state bucket."
  value       = var.region
}