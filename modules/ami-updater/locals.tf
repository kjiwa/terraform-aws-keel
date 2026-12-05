data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  function_name = "${var.name_prefix}-ami-updater"

  metric_namespace = "AmiUpdater"

  age_alarm_days = var.ami_max_age_days + 7

  arn_prefix = "arn:${data.aws_partition.current.partition}"
}
