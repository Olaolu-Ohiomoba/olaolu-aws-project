# Example for the Lab 6 tag rule: PASS: Expiry from a required variable (no default); Terraform validates the format at apply
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
variable "expiry" {
  description = "Expiry date for this session (YYYY-MM-DD)"
  type        = string
  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", var.expiry))
    error_message = "Use YYYY-MM-DD."
  }
}

provider "aws" {
  region = "us-east-2"
  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "dev"
      Owner       = "Olaolu-Ohiomoba"
      ManagedBy   = "terraform"
      Lab         = "06-finops"
      Repository  = "Olaolu-Ohiomoba/olaolu-aws-project"
      CostCenter  = "portfolio-labs"
      Expiry      = var.expiry
    }
  }
}
