module "network" {
  source = "../../../../modules/network"

  name       = "olaolu-dev"
  cidr_block = "10.10.0.0/16"
  az_count   = 2
}