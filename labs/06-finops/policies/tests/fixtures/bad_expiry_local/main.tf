# Example for the Lab 6 tag rule: FAIL: Expiry from a local (Checkov evaluates 2026-12-31 as 1983)
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
locals {
  expiry = "2026-12-31"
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
      Expiry      = local.expiry
    }
  }
}
