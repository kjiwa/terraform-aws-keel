variable "name" {
  description = "Prefix of every resource name and SSM parameter path this module creates (string, lowercase letters, digits and hyphens)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*$", var.name))
    error_message = "name must start with a lowercase letter and contain only lowercase letters, digits and hyphens."
  }
}

variable "region" {
  description = "Region of the instance, the SSM parameters and the Lambda (string)."
  type        = string
}

variable "asg_name" {
  description = "Auto Scaling group whose running instance the VPC origins target (string). Pass the group's id, not a literal, so a first apply waits for the group to launch an instance."
  type        = string
}

variable "distribution_id" {
  description = "ID of the CloudFront distribution whose origins the Lambda repoints (string)."
  type        = string
}

variable "distribution_arn" {
  description = "ARN of that distribution (string); the Lambda's CloudFront write access is scoped to it."
  type        = string
}

variable "roles" {
  description = "Origins of the distribution that follow the instance, keyed by role (map of object): the distribution's origin id, the instance port, exactly one primary, name_suffix appended to the VPC origin name, and ssm_suffix appended to the id parameter's path. The primary always repoints; the others back off when the account nears the VPC origin quota."
  type = map(object({
    origin_id   = string
    http_port   = number
    primary     = optional(bool, false)
    name_suffix = optional(string, "")
    ssm_suffix  = optional(string, "")
  }))

  validation {
    condition     = length(var.roles) > 0
    error_message = "roles must name at least one role."
  }

  validation {
    condition     = length([for role in var.roles : role if role.primary]) == 1
    error_message = "Exactly one role must be primary: it is the one a quota shortage must never block."
  }

  validation {
    condition = (
      length(distinct([for role in var.roles : role.name_suffix])) == length(var.roles)
      && length(distinct([for role in var.roles : role.ssm_suffix])) == length(var.roles)
    )
    error_message = "Every role needs its own name_suffix and ssm_suffix, because they make the VPC origin names and the id parameter paths unique, and the Lambda matches origins it created by name."
  }

  validation {
    condition     = alltrue([for key in keys(var.roles) : can(regex("^[a-z][a-z0-9-]*$", key))])
    error_message = "Role keys must start with a lowercase letter and contain only lowercase letters, digits and hyphens."
  }
}

variable "vpc_origin_generation" {
  description = "Suffix of each VPC origin's name, which CloudFront requires to be unique per account (number). Bump it to force a clean replacement."
  type        = number
  default     = 1
}

variable "schedule_expression" {
  description = "EventBridge schedule of the reconcile that picks up whatever the instance-running run missed or deferred (string): a missed event, an origin still deploying when its wait ran out, a secondary role that backed off, the sweep of replaced origins."
  type        = string
  default     = "rate(5 minutes)"
}

variable "active" {
  description = "Whether the schedule and the instance-running rule are enabled (bool). When false the rules are disabled, for a group scaled to zero."
  type        = bool
  default     = true
}

variable "require_instance" {
  description = "Whether the plan fails when the Auto Scaling group has no running instance (bool). CloudFront rejects a VPC origin created without a real target, so leave it true for a new deployment. Set it false for one whose group may be scaled to zero and woken in a single apply: its VPC origins already exist, and a placeholder target is ignored by their lifecycle."
  type        = bool
  default     = true
}

variable "log_group_retention_days" {
  description = "Days to retain the Lambda's CloudWatch log group (number). Must be a retention value CloudWatch Logs accepts."
  type        = number
  default     = 30

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_group_retention_days)
    error_message = "log_group_retention_days must be a retention period CloudWatch Logs supports, such as 30, 90, or 365."
  }
}
