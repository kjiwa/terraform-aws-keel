mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_instances" {
    defaults = { ids = ["i-0abc"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "archive" {}

variables {
  name             = "demo"
  region           = "us-east-1"
  asg_name         = "demo-asg"
  distribution_id  = "EDIST"
  distribution_arn = "arn:aws:cloudfront::123456789012:distribution/EDIST"
  roles = {
    web = { origin_id = "demo", http_port = 9000, primary = true }
  }
}

run "names_derive_from_the_prefix_alone" {
  command = plan

  assert {
    condition     = aws_cloudfront_vpc_origin.this["web"].vpc_origin_endpoint_config[0].name == "demo-1"
    error_message = "A role without name_suffix names its VPC origin <name>-<generation>."
  }

  assert {
    condition     = aws_ssm_parameter.this["web"].name == "/demo/edge/vpc-origin"
    error_message = "A role without ssm_suffix publishes to /<name>/edge/vpc-origin."
  }

  assert {
    condition     = aws_lambda_function.this.function_name == "demo-repoint" && aws_cloudwatch_log_group.this.name == "/aws/lambda/demo-repoint" && aws_iam_role.this.name == "demo-repoint"
    error_message = "The function, log group and role are <name>-repoint."
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables.LOCK_PARAMETER == "/demo/edge/repoint-lock" && aws_lambda_function.this.environment[0].variables.PENDING_PARAMETER == "/demo/edge/repoint-pending"
    error_message = "The lock and pending parameters are /<name>/edge/repoint-lock and repoint-pending."
  }

  assert {
    condition     = aws_cloudwatch_event_rule.this.name == "demo-repoint" && aws_cloudwatch_event_rule.instance_running.name == "demo-repoint-instance-running"
    error_message = "The rules are <name>-repoint and <name>-repoint-instance-running."
  }
}

run "suffixes_reproduce_a_two_role_name_set" {
  command = plan

  variables {
    name                  = "app"
    vpc_origin_generation = 3
    roles = {
      web = { origin_id = "app", http_port = 9000, primary = true, ssm_suffix = "/web" }
      api = { origin_id = "app-api", http_port = 9001, name_suffix = "-api", ssm_suffix = "/api" }
    }
  }

  assert {
    condition     = aws_cloudfront_vpc_origin.this["web"].vpc_origin_endpoint_config[0].name == "app-3" && aws_cloudfront_vpc_origin.this["api"].vpc_origin_endpoint_config[0].name == "app-api-3"
    error_message = "VPC origins are <name><name_suffix>-<generation>."
  }

  assert {
    condition     = aws_cloudfront_vpc_origin.this["web"].tags.Name == "app-vpc-origin" && aws_cloudfront_vpc_origin.this["api"].tags.Name == "app-api-vpc-origin"
    error_message = "The Name tags are <name><name_suffix>-vpc-origin."
  }

  assert {
    condition     = aws_ssm_parameter.this["web"].name == "/app/edge/vpc-origin/web" && aws_ssm_parameter.this["api"].name == "/app/edge/vpc-origin/api"
    error_message = "Parameters are /<name>/edge/vpc-origin<ssm_suffix>."
  }

  assert {
    condition     = aws_lambda_function.this.function_name == "app-repoint" && aws_cloudwatch_event_rule.instance_running.name == "app-repoint-instance-running" && aws_lambda_function.this.environment[0].variables.LOCK_PARAMETER == "/app/edge/repoint-lock"
    error_message = "Function, rule and lock names derive from the prefix."
  }
}

run "lambda_receives_the_roles" {
  command = plan

  variables {
    roles = {
      web = { origin_id = "demo", http_port = 9000, primary = true }
      api = { origin_id = "demo-api", http_port = 9001, name_suffix = "-api", ssm_suffix = "/api" }
    }
  }

  assert {
    condition = jsondecode(aws_lambda_function.this.environment[0].variables.ROLES) == [
      { role = "api", origin_id = "demo-api", name_suffix = "-api", ssm_parameter = "/demo/edge/vpc-origin/api", primary = false },
      { role = "web", origin_id = "demo", name_suffix = "", ssm_parameter = "/demo/edge/vpc-origin", primary = true },
    ]
    error_message = "The Lambda must receive every role with its origin id, name suffix, parameter and primary flag."
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables.ASG_NAME == "demo-asg" && aws_lambda_function.this.environment[0].variables.DISTRIBUTION_ID == "EDIST"
    error_message = "The Lambda must receive the group and the distribution."
  }
}

run "schedule_and_instance_running_rules" {
  command = plan

  assert {
    condition     = aws_cloudwatch_event_rule.this.schedule_expression == "rate(5 minutes)" && aws_cloudwatch_event_rule.this.state == "ENABLED"
    error_message = "The schedule defaults to five minutes and is enabled."
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_rule.instance_running.event_pattern).detail.state == ["running"] && jsondecode(aws_cloudwatch_event_rule.instance_running.event_pattern).source == ["aws.ec2"]
    error_message = "The event rule must fire when an instance enters running."
  }

  assert {
    condition     = aws_cloudwatch_event_target.instance_running.rule == "demo-repoint-instance-running" && aws_lambda_permission.instance_running.principal == "events.amazonaws.com"
    error_message = "The event rule must target the Lambda, which must allow events to invoke it."
  }
}

run "inactive_disables_both_rules" {
  command = plan

  variables {
    active              = false
    schedule_expression = "rate(10 minutes)"
  }

  assert {
    condition     = aws_cloudwatch_event_rule.this.state == "DISABLED" && aws_cloudwatch_event_rule.instance_running.state == "DISABLED" && aws_cloudwatch_event_rule.this.schedule_expression == "rate(10 minutes)"
    error_message = "active = false disables both rules, and the schedule is configurable."
  }
}

run "a_group_without_an_instance_fails_clearly_by_default" {
  command = plan

  override_data {
    target = data.aws_instances.this
    values = { ids = [] }
  }

  expect_failures = [aws_cloudfront_vpc_origin.this["web"]]
}

run "a_group_that_may_wake_from_zero_plans_without_an_instance" {
  command = plan

  variables {
    require_instance = false
  }

  override_data {
    target = data.aws_instances.this
    values = { ids = [] }
  }

  assert {
    condition     = aws_cloudfront_vpc_origin.this["web"].vpc_origin_endpoint_config[0].name == "demo-1"
    error_message = "With require_instance = false a group scaled to zero still plans, so it can wake in one apply."
  }
}

run "an_inactive_group_still_needs_an_instance_unless_told_otherwise" {
  command = plan

  variables {
    active = false
  }

  override_data {
    target = data.aws_instances.this
    values = { ids = [] }
  }

  expect_failures = [aws_cloudfront_vpc_origin.this["web"]]
}
