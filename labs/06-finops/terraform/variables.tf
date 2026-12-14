variable "region" {
  type        = string
  default     = "us-east-2" # the project account's fixed Region
  description = "AWS Region the janitor runs in and looks at."
}

variable "report_email" {
  type        = string
  description = "Email address that receives the janitor report (set in terraform.tfvars, never committed)."
}

variable "schedule" {
  type        = string
  default     = "cron(0 7 * * ? *)" # every day at 07:00 UTC
  description = "EventBridge Scheduler expression for the daily run."
}

variable "cleanup_enabled" {
  type        = bool
  default     = true # decision P6-6: clean-up stays on after the Phase 6 drill (Phase 7 decides keep/destroy)
  description = <<-EOT
    true: DRY_RUN=false and the role gets the clean-up policy (dev waste only, after the grace period).
    false: report-only, and the clean-up policy is not created at all (no write permission).
    Changed by pull request and a laptop apply (ADR-001); a quick switch-off: plan -var cleanup_enabled=false.
  EOT
}

variable "package_path" {
  type        = string
  default     = "build/janitor.zip"
  description = "Deployment package made by build.py (code + pinned boto3, decision P5-8)."
}
