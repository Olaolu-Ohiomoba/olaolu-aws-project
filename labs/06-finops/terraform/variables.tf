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

variable "package_path" {
  type        = string
  default     = "build/janitor.zip"
  description = "Deployment package made by build.py (code + pinned boto3, decision P5-8)."
}
