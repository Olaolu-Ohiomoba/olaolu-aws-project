variable "trail_name" {
  description = "Name of the CloudTrail trail."
  type        = string
}

variable "trail_bucket_name" {
  description = "Globally unique name for the CloudTrail log bucket."
  type        = string
}

variable "log_retention_days" {
  description = "Days to keep CloudTrail log files before deleting them."
  type        = number
  default     = 365

  validation {
    condition     = var.log_retention_days >= 90
    error_message = "Keep audit logs for at least 90 days."
  }
}