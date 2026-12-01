output "trail_arn" {
  description = "ARN of the CloudTrail trail."
  value       = aws_cloudtrail.this.arn
}

output "trail_bucket_name" {
  description = "Name of the CloudTrail log bucket."
  value       = aws_s3_bucket.trail.bucket
}