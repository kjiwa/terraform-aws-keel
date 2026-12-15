output "function_name" {
  description = "Updater Lambda function name; invoke it to run the updater outside its schedule."
  value       = aws_lambda_function.this.function_name
}

output "alarm_names" {
  description = "Alarms for a running AMI far past ami_max_age_days and for updater failures."
  value       = [aws_cloudwatch_metric_alarm.age.alarm_name, aws_cloudwatch_metric_alarm.errors.alarm_name]
}

output "refresh_reason_param" {
  description = "SSM parameter the updater writes the reason and id of each refresh it starts to, as JSON {time, refresh_id, reason}; {} until the first one (object of name and arn)."
  value       = { name = aws_ssm_parameter.refresh_reason.name, arn = aws_ssm_parameter.refresh_reason.arn }
}
