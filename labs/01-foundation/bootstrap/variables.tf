variable "region" {
  description = "AWS Region for all resources (fixed for this account type)."
  type        = string
  default     = "us-east-2"
}

variable "state_bucket_name" {
  description = "Globally unique name for the Terraform state bucket."
  type        = string
  default     = "olaolu-aws-project-tfstate-afbd78"
}