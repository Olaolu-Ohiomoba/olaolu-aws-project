terraform {
  backend "s3" {
    bucket       = "olaolu-aws-project-tfstate-afbd78"
    key          = "ci-identity/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}