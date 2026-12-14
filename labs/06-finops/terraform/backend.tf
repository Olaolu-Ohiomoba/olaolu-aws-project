# Lab 6 state lives in the Lab 1 state bucket under its own key (Lab 6 decision D1).
# Laptop apply only (ADR-001): the pipeline never plans or applies this root.
terraform {
  backend "s3" {
    bucket       = "olaolu-aws-project-tfstate-afbd78"
    key          = "lab6/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}
