module "network" {
  source = "../../../../modules/network"

  name               = "olaolu-prod"
  cidr_block         = "10.20.0.0/16"
  availability_zones = ["us-east-2a", "us-east-2b"]
}