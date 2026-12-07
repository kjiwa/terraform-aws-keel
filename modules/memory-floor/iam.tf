data "aws_iam_policy_document" "assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name               = var.function_name
  assume_role_policy = data.aws_iam_policy_document.assume_role.json

  tags = {
    Name = var.function_name
  }
}

data "aws_iam_policy_document" "this" {
  # The Auto Scaling describe call takes no resource.
  statement {
    sid       = "Describe"
    effect    = "Allow"
    actions   = ["autoscaling:DescribeAutoScalingGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "ManageGroup"
    effect    = "Allow"
    actions   = ["autoscaling:UpdateAutoScalingGroup"]
    resources = ["${local.arn_prefix}:autoscaling:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.asg_name}"]
  }

  # UpdateAutoScalingGroup checks the caller may launch from the template: it
  # needs RunInstances, CreateTags when the template tags instances, and
  # PassRole for the instance role (each found by AccessDenied on a live group).
  # The conditions are the ones a live probe found necessary; unconditional
  # variants are not acceptable.
  statement {
    sid       = "LaunchFromTemplates"
    effect    = "Allow"
    actions   = ["ec2:RunInstances"]
    resources = ["*"]

    condition {
      test     = "ArnEquals"
      variable = "ec2:LaunchTemplate"
      values   = [for id in values(var.launch_template_ids) : "${local.arn_prefix}:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:launch-template/${id}"]
    }
  }

  statement {
    sid       = "TagLaunches"
    effect    = "Allow"
    actions   = ["ec2:CreateTags"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances"]
    }
  }

  dynamic "statement" {
    for_each = length(var.instance_role_arns) > 0 ? [1] : []

    content {
      sid       = "PassInstanceRoles"
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = var.instance_role_arns

      condition {
        test     = "StringEquals"
        variable = "iam:PassedToService"
        values   = ["ec2.amazonaws.com"]
      }
    }
  }

  statement {
    sid       = "WriteLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.this.arn}:*"]
  }
}

resource "aws_iam_role_policy" "this" {
  name   = var.function_name
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.this.json
}
