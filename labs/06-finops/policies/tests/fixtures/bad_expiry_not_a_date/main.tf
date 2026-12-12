# Example for the Lab 6 tag rule: FAIL: Expiry looks like a date but does not exist
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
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
      Expiry      = "2026-02-30"
    }
  }
}
