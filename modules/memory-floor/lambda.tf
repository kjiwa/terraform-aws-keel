data "archive_file" "this" {
  type        = "zip"
  source_file = "${path.module}/lambda/memory_floor.py"
  output_path = "${path.module}/lambda/memory_floor.zip"
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = var.log_group_retention_days
}

resource "aws_lambda_function" "this" {
  function_name    = var.function_name
  role             = aws_iam_role.this.arn
  runtime          = "python3.13"
  handler          = "memory_floor.handler"
  filename         = data.archive_file.this.output_path
  source_code_hash = data.archive_file.this.output_base64sha256
  architectures    = ["arm64"]
  memory_size      = 128
  timeout          = 60

  # Without this the runtime can auto-create the log group first and
  # Terraform's create then conflicts.
  depends_on = [aws_cloudwatch_log_group.this]

  environment {
    variables = {
      ASG_NAME       = var.asg_name
      MEMORY_MIB_MIN = tostring(var.memory_mib.min)
      MEMORY_MIB_MAX = tostring(var.memory_mib.max)
    }
  }

  tags = {
    Name = var.function_name
  }
}
