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