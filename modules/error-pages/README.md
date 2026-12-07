# error-pages

Static CloudFront error pages for 502, 503 and 504: a private S3 bucket that only the named distribution can read, an origin access control, and one HTML page per code. The pages carry no script, follow the visitor's light or dark scheme, and offer a "Try again" link to `/` and an optional status link. CloudFront keeps the real status code, so monitors still see the failure. A custom error response applies to the whole distribution: an application's own 502, 503 or 504 body, such as a JSON API error, is replaced by these pages, so use the module only where those codes mean the origin is down.

`theme_css` replaces the bundled tokens (`web/theme.css`); define every custom property the bundled file defines.

The caller's provider sets the region and default tags.

```hcl
module "error_pages" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/error-pages?ref=<sha>" # vX.Y.Z

  name             = "example"
  title            = "Example"
  distribution_arn = aws_cloudfront_distribution.this.arn
}

data "aws_cloudfront_cache_policy" "caching_disabled" {
  name = "Managed-CachingDisabled"
}

resource "aws_cloudfront_distribution" "this" {
  # ...

  origin {
    origin_id                = module.error_pages.origin.id
    domain_name              = module.error_pages.origin.domain_name
    origin_access_control_id = module.error_pages.origin.origin_access_control_id
  }

  ordered_cache_behavior {
    path_pattern           = module.error_pages.path_pattern
    target_origin_id       = module.error_pages.origin.id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.caching_disabled.id
  }

  dynamic "custom_error_response" {
    for_each = module.error_pages.custom_error_responses
    content {
      error_code            = custom_error_response.value.error_code
      response_code         = custom_error_response.value.response_code
      response_page_path    = custom_error_response.value.response_page_path
      error_caching_min_ttl = custom_error_response.value.error_caching_min_ttl
    }
  }
}
```

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.15 |
| aws | >= 6.45 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudfront_origin_access_control.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_origin_access_control) | resource |
| [aws_s3_bucket.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_ownership_controls.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_object.pages](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| distribution\_arn | ARN of the CloudFront distribution that serves the pages; the bucket policy grants read to it alone (string). | `string` | n/a | yes |
| name | Prefix for the bucket (name-error-pages) and the origin access control (name-errors), lowercase letters, digits and hyphens (string). | `string` | n/a | yes |
| title | Name shown on the page, such as the service's name (string). It is HTML-escaped. | `string` | n/a | yes |
| status\_url | Extra link on the page to a status page (string), a path starting with / or an https:// URL; null shows none. | `string` | `null` | no |
| theme\_css | Stylesheet that replaces the bundled neutral light and dark tokens (string); null keeps them. It sets the custom properties --bg, --fg, --muted, --surface, --border, --accent, --accent-fg and --focus on :root, and optionally --font-body. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| custom\_error\_responses | One custom error response per code, for the distribution's custom\_error\_response blocks. The response keeps the real status. |
| origin | Values for the distribution's S3 origin: id, domain\_name and origin\_access\_control\_id. |
| path\_pattern | Path pattern of the ordered cache behavior that serves the pages from the origin. |
<!-- END_TF_DOCS -->