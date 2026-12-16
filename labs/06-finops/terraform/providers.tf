provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "shared" # the janitor looks at the whole account, it is not part of dev or prod
      Owner       = "Olaolu-Ohiomoba"
      ManagedBy   = "terraform"
      Lab         = "06-finops"
      Repository  = "Olaolu-Ohiomoba/olaolu-aws-project"
      CostCenter  = "portfolio-labs"
      Expiry      = "2027-05-29" # Free plan end: the janitor then reports its own Expiry as passed, prompting a keep/destroy review (P7-2)
    }
  }
}
