mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-west-2", name = "us-west-2" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "archive" {}

variables {
  function_name       = "demo-memory-floor"
  asg_name            = "demo-asg"
  launch_template_ids = { arm64 = "lt-0123456789abcdef0", x86_64 = "lt-0123456789abcdef1" }
  memory_mib          = { min = 1024, max = 8192 }
}

run "function_is_configured_from_the_inputs" {
  command = plan

  assert {
    condition     = aws_lambda_function.this.function_name == "demo-memory-floor" && aws_lambda_function.this.runtime == "python3.13"
    error_message = "The function must carry the given name on python3.13."
  }

  assert {
    condition = (
      aws_lambda_function.this.environment[0].variables["ASG_NAME"] == "demo-asg"
      && aws_lambda_function.this.environment[0].variables["MEMORY_MIB_MIN"] == "1024"
      && aws_lambda_function.this.environment[0].variables["MEMORY_MIB_MAX"] == "8192"
    )
    error_message = "The environment must carry the group and the bounds the handler reads."
  }
}

run "update_is_scoped_to_the_group" {
  command = plan

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.this.statement : s
      if contains(s.actions, "autoscaling:UpdateAutoScalingGroup") && toset(s.resources) == toset(["arn:aws:autoscaling:us-west-2:123456789012:autoScalingGroup:*:autoScalingGroupName/demo-asg"])
    ]) == 1
    error_message = "UpdateAutoScalingGroup must be granted once, on the named group only."
  }

  assert {
    condition     = length([for s in data.aws_iam_policy_document.this.statement : s if contains(s.actions, "autoscaling:StartInstanceRefresh")]) == 0
    error_message = "The function never starts a refresh."
  }
}

run "run_instances_is_conditioned_on_the_templates" {
  command = plan

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.this.statement : s
      if contains(s.actions, "ec2:RunInstances")
      && length(s.condition) == 1
      && one(s.condition).test == "ArnEquals"
      && one(s.condition).variable == "ec2:LaunchTemplate"
      && toset(one(s.condition).values) == toset(["arn:aws:ec2:us-west-2:123456789012:launch-template/lt-0123456789abcdef0", "arn:aws:ec2:us-west-2:123456789012:launch-template/lt-0123456789abcdef1"])
    ]) == 1
    error_message = "RunInstances must be conditioned on the launch template ARNs."
  }
}

run "tags_are_created_only_by_launches" {
  command = plan

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.this.statement : s
      if contains(s.actions, "ec2:CreateTags")
      && length(s.condition) == 1
      && one(s.condition).variable == "ec2:CreateAction"
      && one(s.condition).values == tolist(["RunInstances"])
    ]) == 1
    error_message = "CreateTags must be conditioned on ec2:CreateAction = RunInstances."
  }
}

run "no_write_action_is_unconditioned_on_every_resource" {
  command = plan

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.this.statement : (
        anytrue([for a in s.actions : startswith(a, "ec2:") || startswith(a, "iam:") || a == "autoscaling:UpdateAutoScalingGroup"]) && contains(s.resources, "*") ? length(s.condition) > 0 : true
      )
    ])
    error_message = "A write action on every resource must carry a condition."
  }
}

run "pass_role_is_limited_to_the_instance_roles" {
  command = plan
  variables {
    instance_role_arns = ["arn:aws:iam::123456789012:role/demo"]
  }

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.this.statement : s
      if contains(s.actions, "iam:PassRole")
      && toset(s.resources) == toset(["arn:aws:iam::123456789012:role/demo"])
      && one(s.condition).variable == "iam:PassedToService"
      && one(s.condition).values == tolist(["ec2.amazonaws.com"])
    ]) == 1
    error_message = "PassRole must be granted for exactly the instance roles, to EC2 only."
  }
}

run "no_pass_role_without_instance_roles" {
  command = plan

  assert {
    condition     = length([for s in data.aws_iam_policy_document.this.statement : s if contains(s.actions, "iam:PassRole")]) == 0
    error_message = "Templates without an instance profile need no PassRole."
  }
}

run "bounds_must_be_powers_of_two" {
  command = plan
  variables {
    memory_mib = { min = 1536, max = 8192 }
  }

  expect_failures = [var.memory_mib]
}

run "min_cannot_exceed_max" {
  command = plan
  variables {
    memory_mib = { min = 4096, max = 2048 }
  }

  expect_failures = [var.memory_mib]
}

run "bounds_stop_below_two_to_the_twenty_first" {
  command = plan
  variables {
    memory_mib = { min = 1024, max = 2097152 }
  }

  expect_failures = [var.memory_mib]
}

run "log_group_retention_follows_the_input" {
  command = plan
  variables {
    log_group_retention_days = 90
  }

  assert {
    condition     = aws_cloudwatch_log_group.this.retention_in_days == 90
    error_message = "The log group must keep logs for log_group_retention_days."
  }
}

run "log_group_retention_defaults_to_thirty_days" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.this.retention_in_days == 30 && aws_cloudwatch_log_group.this.name == "/aws/lambda/demo-memory-floor"
    error_message = "The log group must be named for the function and keep 30 days by default."
  }
}

run "launch_template_ids_cannot_be_empty" {
  command = plan
  variables {
    launch_template_ids = {}
  }

  expect_failures = [var.launch_template_ids]
}
