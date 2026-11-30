provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "olaolu-aws-project"
      Environment = "shared"
      Owner       = "Olaolu-Ohiomoba"
      ManagedBy   = "terraform"
      Lab         = "01-foundation"

    }
  }
}