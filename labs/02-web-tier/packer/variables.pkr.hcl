# Inputs for the Lab 2 golden image. Nothing here is secret: IDs are looked up
# at build time by name, so the template survives a rebuild of the dev VPC.

variable "region" {
  type        = string
  default     = "us-east-2" # the project account's fixed Region
  description = "AWS Region for the build and the AMI."
}

variable "instance_type" {
  type        = string
  default     = "t4g.small" # Arm (Graviton); the same type the web servers use (D6)
  description = "Instance type of the temporary build server."
}

variable "build_subnet_name" {
  type        = string
  default     = "olaolu-dev-public-us-east-2a" # Lab 1 dev public subnet (D6: no default VPC)
  description = "Name tag of the public subnet the build server runs in."
}

variable "source_ami_parameter" {
  type        = string
  default     = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
  description = "AWS public SSM parameter holding the latest Amazon Linux 2023 Arm image ID."
}

variable "health_fault" {
  type        = bool
  default     = false
  description = "Phase 5 rollback drill only: build a BROKEN image (/health returns 500), named olaolu-broken-web-*."
}

variable "app_version" {
  type        = string
  default     = ""
  description = "Version label written into the app's settings; empty means the build timestamp."
}
