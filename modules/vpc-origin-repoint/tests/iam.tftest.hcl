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
    web = { origin_id = "demo", http_port = 9000, primary = true, ssm_suffix = "/web" }
    api = { origin_id = "demo-api", http_port = 9001, name_suffix = "-api", ssm_suffix = "/api" }
  }
}

run "distribution_actions_are_scoped_to_the_distribution" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["cloudfront:GetDistribution", "cloudfront:GetDistributionConfig", "cloudfront:UpdateDistribution"])
      && s.resources == toset(["arn:aws:cloudfront::123456789012:distribution/EDIST"])
    ])
    error_message = "Get/UpdateDistribution must be scoped to the distribution ARN."
  }
}

run "vpc_origin_get_and_delete_are_scoped_to_vpc_origins" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["cloudfront:GetVpcOrigin", "cloudfront:DeleteVpcOrigin"])
      && s.resources == toset(["arn:aws:cloudfront::123456789012:vpcorigin/*"])
    ])
    error_message = "Get/DeleteVpcOrigin must be scoped to vpcorigin/* in the account."
  }
}

run "only_create_and_list_vpc_origins_take_a_wildcard_among_cloudfront_actions" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["cloudfront:CreateVpcOrigin", "cloudfront:ListVpcOrigins"])
      && s.resources == toset(["*"])
    ])
    error_message = "Create/ListVpcOrigins take no resource and belong alone on *."
  }

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.this.statement : s
      if anytrue([for a in s.actions : startswith(a, "cloudfront:")]) && contains(s.resources, "*")
    ]) == 1
    error_message = "No other CloudFront action may be granted on *."
  }
}

run "create_vpc_origin_target_describe_actions_are_granted" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["ec2:DescribeInstances", "ec2:DescribeInternetGateways", "elasticloadbalancing:DescribeLoadBalancers", "elasticloadbalancing:DescribeListeners"])
      && s.resources == toset(["*"])
    ])
    error_message = "CreateVpcOrigin authorizes against the target and needs these describe actions."
  }
}

run "lock_and_pending_parameters_are_scoped_to_themselves" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["ssm:GetParameter", "ssm:PutParameter", "ssm:DeleteParameter"])
      && s.resources == toset([
        "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/repoint-lock",
        "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/repoint-pending",
      ])
    ])
    error_message = "Delete and Put/GetParameter on the lock must be scoped to the lock and pending parameters."
  }
}

run "role_parameters_are_the_only_other_ssm_resources" {
  command = plan

  override_resource {
    target          = aws_ssm_parameter.this["web"]
    override_during = plan
    values          = { arn = "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/vpc-origin/web" }
  }

  override_resource {
    target          = aws_ssm_parameter.this["api"]
    override_during = plan
    values          = { arn = "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/vpc-origin/api" }
  }

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.this.statement :
      s.actions == toset(["ssm:GetParameter", "ssm:PutParameter"])
      && s.resources == toset([
        "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/vpc-origin/web",
        "arn:aws:ssm:us-east-1:123456789012:parameter/demo/edge/vpc-origin/api",
      ])
    ])
    error_message = "Get/PutParameter must be scoped to the role parameters."
  }
}
