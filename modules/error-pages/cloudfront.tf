resource "aws_cloudfront_origin_access_control" "this" {
  name                              = "${var.name}-errors"
  description                       = "Reads the error-page bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}
