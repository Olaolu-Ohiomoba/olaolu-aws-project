# Lab 2 state lives in the Lab 1 state bucket under its own key (decision D1).
terraform {
  backend "s3" {
    bucket       = "olaolu-aws-project-tfstate-afbd78"
    key          = "lab2/dev/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}
