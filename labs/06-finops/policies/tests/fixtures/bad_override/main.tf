# Example for the Lab 6 tag rule: FAIL (resource rule): a resource overrides a required tag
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
      Expiry      = "permanent"
    }
  }
}

resource "aws_vpc" "example" {
  cidr_block = "10.99.0.0/16"
  tags       = { Name = "example", Owner = "someone-else" }
}
