# Example for the Lab 6 tag rule: FAIL: Environment not shared, dev or prod
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
provider "aws" {
  region = "us-east-2"
  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "test"
      Owner       = "Olaolu-Ohiomoba"
      ManagedBy   = "terraform"
      Lab         = "06-finops"
      Repository  = "Olaolu-Ohiomoba/olaolu-aws-project"
      CostCenter  = "portfolio-labs"
      Expiry      = "permanent"
    }
  }
}
