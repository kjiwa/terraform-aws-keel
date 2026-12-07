output "function_name" {
  description = "Function name; invoke it with {\"floor\": MIB} to move the group's memory floor."
  value       = aws_lambda_function.this.function_name
}

output "function_arn" {
  description = "Function ARN, for an invoke permission on the caller's role."
  value       = aws_lambda_function.this.arn
}
