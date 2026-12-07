output "origin" {
  description = "Values for the distribution's S3 origin: id, domain_name and origin_access_control_id."
  value = {
    id                       = aws_s3_bucket.this.id
    domain_name              = aws_s3_bucket.this.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.this.id
  }
}

output "path_pattern" {
  description = "Path pattern of the ordered cache behavior that serves the pages from the origin."
  value       = "/_errors/*"
}

output "custom_error_responses" {
  description = "One custom error response per code, for the distribution's custom_error_response blocks. The response keeps the real status."
  value = [
    for code in sort(keys(local.codes)) : {
      error_code            = tonumber(code)
      response_code         = tonumber(code)
      response_page_path    = "/_errors/${code}.html"
      error_caching_min_ttl = 10
    }
  ]
}
