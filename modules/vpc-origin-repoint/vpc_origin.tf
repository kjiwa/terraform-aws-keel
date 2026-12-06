data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

# Looks up the running instance only to give each VPC origin a real target on
# the first apply. The repoint Lambda owns the target afterwards, so nothing
# here may be read back into the distribution.
data "aws_instances" "this" {
  filter {
    name   = "tag:aws:autoscaling:groupName"
    values = [var.asg_name]
  }

  instance_state_names = ["running"]
}

locals {
  instance_id = try(data.aws_instances.this.ids[0], null)

  # The placeholder only applies when require_instance is false and the group
  # is empty, and only to a VPC origin that already exists: lifecycle ignores
  # the ARN.
  instance_arn = "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/${coalesce(local.instance_id, "i-000000000000000000")}"

  vpc_origin_names   = { for role, config in var.roles : role => "${var.name}${config.name_suffix}-${var.vpc_origin_generation}" }
  ssm_parameters     = { for role, config in var.roles : role => "/${var.name}/edge/vpc-origin${config.ssm_suffix}" }
  lock_parameter     = "/${var.name}/edge/repoint-lock"
  pending_parameter  = "/${var.name}/edge/repoint-pending"
  function_name      = "${var.name}-repoint"
  instance_rule_name = "${var.name}-repoint-instance-running"
}

# VPC origins carry no hourly charge.
resource "aws_cloudfront_vpc_origin" "this" {
  for_each = var.roles

  vpc_origin_endpoint_config {
    name                   = local.vpc_origin_names[each.key]
    arn                    = local.instance_arn
    http_port              = each.value.http_port
    https_port             = 443
    origin_protocol_policy = "http-only"

    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }

  lifecycle {
    precondition {
      condition     = local.instance_id != null || !var.require_instance
      error_message = "Auto Scaling group ${var.asg_name} has no running instance, and CloudFront rejects a VPC origin without a real target. Wait for the Auto Scaling group to launch one and apply again."
    }

    # The repoint Lambda owns the target ARN after creation (lambda/repoint.py).
    ignore_changes = [vpc_origin_endpoint_config[0].arn]

    # CloudFront refuses DeleteVpcOrigin while a distribution still references
    # it, so a destroy-then-create replacement always fails outright.
    create_before_destroy = true
  }

  tags = {
    Name = "${var.name}${each.value.name_suffix}-vpc-origin"
  }
}

# The repoint Lambda moves each distribution origin to a new VPC origin out of
# band and publishes the live id here; the distribution reads these, so
# Terraform never reverts a repoint. The VPC origins above only supply the
# initial value.
resource "aws_ssm_parameter" "this" {
  for_each = var.roles

  name  = local.ssm_parameters[each.key]
  type  = "String"
  value = aws_cloudfront_vpc_origin.this[each.key].id

  lifecycle {
    # The repoint Lambda writes the live VPC origin id.
    ignore_changes = [value]
  }
}
