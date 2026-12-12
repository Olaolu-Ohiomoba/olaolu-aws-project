# Example for the Lab 6 tag rule: PASS: all 8 tags, Expiry permanent; a resource with only a Name tag
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
provider "aws" {
  region = "us-east-2"
  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "shared"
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
  tags       = { Name = "example" }
}
