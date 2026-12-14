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
      Expiry      = "permanent" # for the lab's duration; keep or destroy decided in Phase 7 (P5-6)
    }
  }
}
