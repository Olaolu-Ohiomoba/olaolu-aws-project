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

variable "availability_zones" {
  description = "Availability Zone names to spread subnets across, in order, e.g. [\"us-east-2a\", \"us-east-2b\"]. Pinned explicitly so the set never changes when AWS adds a zone."
  type        = list(string)

  validation {
    condition     = length(var.availability_zones) >= 2 && length(var.availability_zones) <= 3
    error_message = "availability_zones must list 2 or 3 zones (at least 2 for resilience)."
  }

  validation {
    condition     = length(distinct(var.availability_zones)) == length(var.availability_zones)
    error_message = "availability_zones must not contain duplicates."
  }
}