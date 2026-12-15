resource "aws_ssm_parameter" "refresh_reason" {
  name  = "/${var.name_prefix}/ami-updater/refresh-reason"
  type  = "String"
  value = "{}"

  # The updater writes the value after each refresh it starts.
  lifecycle {
    ignore_changes = [value]
  }

  tags = {
    Name = "${local.function_name}-refresh-reason"
  }
}
