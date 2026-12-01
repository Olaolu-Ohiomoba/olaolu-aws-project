variable "region" {
  description = "AWS Region (fixed for this account type)."
  type        = string
  default     = "us-east-2"
}

variable "budget_alert_email" {
  description = "Email address for budget alerts. Set in terraform.tfvars (never committed)."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_alert_email))
    error_message = "budget_alert_email must be a valid email address."
  }
}