variable "name" {
  description = "Name prefix for all resources, e.g. olaolu-dev."
  type        = string
}

variable "cidr_block" {
  description = "IPv4 address range for the VPC, e.g. 10.10.0.0/16."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.cidr_block))
    error_message = "cidr_block must be a valid IPv4 CIDR, such as 10.10.0.0/16."
  }
}

variable "az_count" {
  description = "Number of Availability Zones to spread subnets across."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3 (at least 2 for resilience)."
  }
}