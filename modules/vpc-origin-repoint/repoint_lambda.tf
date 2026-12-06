data "archive_file" "this" {
  type        = "zip"
  source_file = "${path.module}/lambda/repoint.py"
  output_path = "${path.module}/lambda/repoint.zip"
}

resource "aws_lambda_function" "this" {
  function_name    = local.function_name
  role             = aws_iam_role.this.arn
  runtime          = "python3.13"
  handler          = "repoint.handler"
  filename         = data.archive_file.this.output_path
  source_code_hash = data.archive_file.this.output_base64sha256
  architectures    = ["arm64"]
  memory_size      = 128
  # The budget constants in lambda/repoint.py are sized to fit inside this;
  # lambda/test_repoint.py reads it from here.
  timeout = 900

  # No reserved_concurrent_executions: runs serialize on an SSM parameter lock
  # instead (lambda/repoint.py).

  # The schedule can invoke within seconds of creation; without this the
  # runtime auto-creates the log group first and Terraform's create conflicts.
  depends_on = [aws_cloudwatch_log_group.this]

  environment {
    variables = {
      NAME              = var.name
      REGION            = var.region
      PARTITION         = data.aws_partition.current.partition
      ACCOUNT_ID        = data.aws_caller_identity.current.account_id
      DISTRIBUTION_ID   = var.distribution_id
      ASG_NAME          = var.asg_name
      LOCK_PARAMETER    = local.lock_parameter
      PENDING_PARAMETER = local.pending_parameter
      ROLES = jsonencode([
        for role, config in var.roles : {
          role          = role
          origin_id     = config.origin_id
          name_suffix   = config.name_suffix
          ssm_parameter = local.ssm_parameters[role]
          primary       = config.primary
        }
      ])
    }
  }

  tags = {
    Name = local.function_name
  }
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = var.log_group_retention_days

  tags = {
    Name = local.function_name
  }
}

# Two triggers: the instance entering running repoints within seconds, and a
# schedule reconciles whatever that run missed. EC2 state-change events carry
# no tags, so every instance in the account fires the rule; the Lambda finds
# the group's instance and a run with nothing to change is a handful of reads.
# Only running, not pending: the Lambda considers running instances only.
resource "aws_cloudwatch_event_rule" "this" {
  name                = local.function_name
  description         = "Reconcile the CloudFront VPC origins against the running instance."
  schedule_expression = var.schedule_expression
  state               = var.active ? "ENABLED" : "DISABLED"

  tags = {
    Name = local.function_name
  }
}

resource "aws_cloudwatch_event_target" "this" {
  rule      = aws_cloudwatch_event_rule.this.name
  target_id = "repoint-lambda"
  arn       = aws_lambda_function.this.arn
}

resource "aws_cloudwatch_event_rule" "instance_running" {
  name        = local.instance_rule_name
  description = "Repoint the CloudFront VPC origins as soon as an instance is running."
  state       = var.active ? "ENABLED" : "DISABLED"

  event_pattern = jsonencode({
    source        = ["aws.ec2"]
    "detail-type" = ["EC2 Instance State-change Notification"]
    detail        = { state = ["running"] }
  })

  tags = {
    Name = local.instance_rule_name
  }
}

resource "aws_cloudwatch_event_target" "instance_running" {
  rule      = aws_cloudwatch_event_rule.instance_running.name
  target_id = "repoint-lambda"
  arn       = aws_lambda_function.this.arn
}

resource "aws_lambda_permission" "this" {
  statement_id  = "AllowRepointRule"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.this.arn
}

resource "aws_lambda_permission" "instance_running" {
  statement_id  = "AllowRepointInstanceRunningRule"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.instance_running.arn
}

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
  name               = local.function_name
  assume_role_policy = data.aws_iam_policy_document.assume_role.json

  tags = {
    Name = local.function_name
  }
}

data "aws_iam_policy_document" "this" {
  # Per the AWS service authorization reference, Get/DeleteVpcOrigin take a
  # vpcorigin/<id> resource while Create/ListVpcOrigins take none.
  statement {
    sid       = "ManageVpcOrigins"
    effect    = "Allow"
    actions   = ["cloudfront:GetVpcOrigin", "cloudfront:DeleteVpcOrigin"]
    resources = ["arn:${data.aws_partition.current.partition}:cloudfront::${data.aws_caller_identity.current.account_id}:vpcorigin/*"]
  }

  statement {
    sid       = "CreateAndListVpcOrigins"
    effect    = "Allow"
    actions   = ["cloudfront:CreateVpcOrigin", "cloudfront:ListVpcOrigins"]
    resources = ["*"]
  }

  statement {
    sid       = "RepointDistribution"
    effect    = "Allow"
    actions   = ["cloudfront:GetDistribution", "cloudfront:GetDistributionConfig", "cloudfront:UpdateDistribution"]
    resources = [var.distribution_arn]
  }

  # CreateVpcOrigin authorizes the caller against the origin's target as well
  # as the cloudfront:* actions above -- these are required even for an
  # EC2-instance target, not just an ALB/NLB one. Omitting them is what
  # produces a bare AccessDenied on CreateVpcOrigin with no other symptom.
  statement {
    sid    = "DescribeVpcOriginTarget"
    effect = "Allow"
    actions = [
      "ec2:DescribeInstances",
      "ec2:DescribeInternetGateways",
      "elasticloadbalancing:DescribeLoadBalancers",
      "elasticloadbalancing:DescribeListeners",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "PublishVpcOriginIds"
    effect    = "Allow"
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [for parameter in aws_ssm_parameter.this : parameter.arn]
  }

  statement {
    sid     = "RepointLock"
    effect  = "Allow"
    actions = ["ssm:GetParameter", "ssm:PutParameter", "ssm:DeleteParameter"]
    resources = [
      "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.lock_parameter}",
      "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.pending_parameter}",
    ]
  }

  statement {
    sid       = "OwnLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.this.arn}:*"]
  }
}

resource "aws_iam_role_policy" "this" {
  name   = local.function_name
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.this.json
}
