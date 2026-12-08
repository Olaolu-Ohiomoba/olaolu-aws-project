provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "dev"
      Owner       = "Olaolu-Ohiomoba"
      ManagedBy   = "terraform"
      Lab         = "02-web-tier"
      Repository  = "Olaolu-Ohiomoba/olaolu-aws-project"
    }
  }
}
