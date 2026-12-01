variable "github_repository" {
  description = "GitHub repository allowed to use the roles, as owner/repo."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "Use the form owner/repo, for example Olaolu-Ohiomoba/olaolu-aws-project."
  }
}

variable "roles" {
  description = "Roles to create. Key = role name. subjects = what follows 'repo:<owner>/<repo>:' in the token's sub claim, e.g. 'pull_request' or 'environment:prod'."
  type = map(object({
    description         = string
    subjects            = list(string)
    managed_policy_arns = optional(list(string), [])
    inline_policy_json  = optional(string)
  }))

  validation {
    condition = alltrue([
      for r in values(var.roles) :
      length(r.subjects) > 0 && alltrue([for s in r.subjects : !strcontains(s, "*")])
    ])
    error_message = "Every role needs at least one subject, and wildcards (*) are not allowed."
  }
}
variable "github_owner_id" {
  description = "Numeric GitHub owner ID. Set it, with github_repository_id, for repositories that use GitHub's immutable OIDC subject format (sub = repo:owner@ID/repo@ID:...)."
  type        = number
  default     = null
}

variable "github_repository_id" {
  description = "Numeric GitHub repository ID. Must be set together with github_owner_id."
  type        = number
  default     = null

  validation {
    condition     = (var.github_owner_id == null) == (var.github_repository_id == null)
    error_message = "Set both github_owner_id and github_repository_id, or neither."
  }
}