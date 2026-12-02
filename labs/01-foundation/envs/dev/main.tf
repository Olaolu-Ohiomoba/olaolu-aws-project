module "network" {
  source = "../../../../modules/network"

  name               = "olaolu-dev"
  cidr_block         = "10.10.0.0/16"
  availability_zones = ["us-east-2a", "us-east-2b"]
}