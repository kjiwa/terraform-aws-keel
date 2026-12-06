output "vpc_origin_ids" {
  description = "Live VPC origin id per role, read from SSM so a repoint is not reverted; the distribution's origins take their vpc_origin_id from it."
  value       = { for role, parameter in aws_ssm_parameter.this : role => nonsensitive(parameter.value) }
}

output "function_name" {
  description = "Repoint Lambda function name; invoke it to reconcile outside its triggers."
  value       = aws_lambda_function.this.function_name
}

output "function_arn" {
  description = "Repoint Lambda function ARN."
  value       = aws_lambda_function.this.arn
}
