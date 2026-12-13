variable "region" {
  type        = string
  default     = "us-east-2" # the project account's fixed Region
  description = "AWS Region for the web tier."
}

variable "network_name" {
  type        = string
  default     = "olaolu-dev" # name prefix used by the Lab 1 network module
  description = "Name prefix of the Lab 1 network this lab reuses (decision D2)."
}

variable "endpoint_az" {
  type        = string
  default     = "us-east-2a"
  description = "The one Availability Zone that holds the Session Manager interface endpoints (ADR-003)."
}

variable "image_name_pattern" {
  type        = string
  default     = "olaolu-web-*" # newest good image; the drill's broken image is olaolu-broken-web-*
  description = "Name pattern of the golden image to run (the newest match is used). Phase 5 sets it to roll out a specific image."
}

variable "app_port" {
  type        = number
  default     = 8080 # the port the Phase 2 app listens on
  description = "Port the web app listens on."
}

variable "instance_type" {
  type        = string
  default     = "t4g.medium" # DEMO (Lab 6 3E): cost comment test; reverted next
  description = "Instance type of the web servers."
}

variable "min_size" {
  type        = number
  default     = 2
  description = "Fewest web servers (one per AZ)."
}

variable "desired_capacity" {
  type        = number
  default     = 2
  description = "Web servers to run normally."
}

variable "max_size" {
  type        = number
  default     = 4
  description = "Most web servers the group may scale to."
}

# Lab 6 tag standard: every Lab 2 session states when its resources may be
# removed. No default on purpose (Checkov would evaluate a date default as
# arithmetic, and a default would hide the decision).
variable "expiry" {
  description = "Expiry tag for this session's resources, YYYY-MM-DD (e.g. tomorrow)"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", var.expiry))
    error_message = "expiry must be a date in the form YYYY-MM-DD."
  }
}
