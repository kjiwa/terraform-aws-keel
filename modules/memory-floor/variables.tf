variable "function_name" {
  description = "Name of the Lambda function (string); the caller chooses it so its own IAM policy can reference the function's ARN without a dependency cycle."
  type        = string
}

variable "asg_name" {
  description = "Name of the Auto Scaling group whose memory floor the function moves (string)."
  type        = string
}

variable "launch_template_ids" {
  description = "Launch template ID per architecture the group uses (map of string); scopes the RunInstances and CreateTags that UpdateAutoScalingGroup requires of its caller."
  type        = map(string)

  validation {
    condition     = length(var.launch_template_ids) > 0
    error_message = "launch_template_ids must name at least one launch template, or the RunInstances grant would match nothing."
  }
}

variable "instance_role_arns" {
  description = "ARNs of the IAM roles behind the launch templates' instance profiles (list of string). UpdateAutoScalingGroup needs the caller to be able to pass them; leave empty for templates without an instance profile."
  type        = list(string)
  default     = []
}

variable "memory_mib" {
  description = "Bounds in MiB the function accepts for the floor (object): min and max, each a power of two from 512 to 1048576, min no greater than max."
  type = object({
    min = number
    max = number
  })

  validation {
    condition     = alltrue([for bound in [var.memory_mib.min, var.memory_mib.max] : contains([for k in range(9, 21) : pow(2, k)], bound)])
    error_message = "memory_mib.min and memory_mib.max must each be a power of two from 512 to 1048576."
  }

  validation {
    condition     = var.memory_mib.min <= var.memory_mib.max
    error_message = "memory_mib.min must not exceed memory_mib.max."
  }
}

variable "log_group_retention_days" {
  description = "Days to retain the function's CloudWatch log group (number). Must be a retention value CloudWatch Logs accepts."
  type        = number
  default     = 30

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_group_retention_days)
    error_message = "log_group_retention_days must be a retention period CloudWatch Logs supports, such as 30, 90, or 365."
  }
}
