# error-pages

Static CloudFront error pages for 502, 503 and 504: a private S3 bucket that only the named distribution can read, an origin access control, and one HTML page per code. Each page is a centered card with a "Try again" link to `/` and an optional status link below it, titled `<heading> - <suite name>`, or `<heading> - <title>` without a suite. The pages carry no script and follow the visitor's light or dark scheme. CloudFront keeps the real status code, so monitors still see the failure. A custom error response applies to the whole distribution: an application's own 502, 503 or 504 body, such as a JSON API error, is replaced by these pages, so use the module only where those codes mean the origin is down.

`theme_css` replaces the bundled tokens (`web/theme.css`); define every custom property the bundled file defines.

`suite` adds a bar holding the home link alone: `icon_svg` and the suite's name. It needs `suite_css`, the suite kit stylesheet (its first line is `/* suite-kit 1 */`), which the page inlines and which styles the bar, the card, the buttons and the status footer; `theme_css` still sets the colours and `--font-display`. Without `suite` the page carries its own card styles. `icon_svg` and `fonts` are served under `/_errors/`, which the same cache behavior and bucket policy cover. A content security policy on that behavior must allow inline styles and same-origin images and fonts.

The caller's provider sets the region and default tags.

```hcl
module "error_pages" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/error-pages?ref=<sha>" # vX.Y.Z

  name             = "example"
  title            = "Example"
  distribution_arn = aws_cloudfront_distribution.this.arn

  suite = {
    name = "Example"
    url  = "https://example.com/"
  }
  suite_css = module.portal.suite_css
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
| [aws_s3_object.fonts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |
| [aws_s3_object.icon](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |
| [aws_s3_object.pages](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| distribution\_arn | ARN of the CloudFront distribution that serves the pages; the bucket policy grants read to it alone (string). | `string` | n/a | yes |
| name | Prefix for the bucket (name-error-pages) and the origin access control (name-errors), lowercase letters, digits and hyphens (string). | `string` | n/a | yes |
| title | Name shown on the page, such as the service's name (string). It is HTML-escaped. | `string` | n/a | yes |
| fonts | Web fonts served from /\_errors/fonts/ and declared on the pages (list of objects); theme\_css names the families it uses. | ```list(object({ family = string weight = number woff2_base64 = string }))``` | `[]` | no |
| icon\_svg | SVG markup served at /\_errors/icon.svg as the favicon and the suite bar's mark (string); null shows neither. | `string` | `null` | no |
| status\_url | Extra link on the page to a status page (string), a path starting with / or an https:// URL; null shows none. | `string` | `null` | no |
| suite | Suite bar above the card (object): the suite's name and its home url, a path starting with / or an https:// URL; null shows no bar. | ```object({ name = string url = string })``` | `null` | no |
| suite\_css | The suite kit stylesheet (string), inlined when suite is set; its first line must be /* suite-kit 1 */. | `string` | `null` | no |
| theme\_css | Stylesheet that replaces the bundled neutral light and dark tokens (string); null keeps them. It sets the custom properties --bg, --surface, --text, --muted, --border, --accent, --on-accent and --focus on :root, and optionally --font-body, --font-display and --radius. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| custom\_error\_responses | One custom error response per code, for the distribution's custom\_error\_response blocks. The response keeps the real status. |
| origin | Values for the distribution's S3 origin: id, domain\_name and origin\_access\_control\_id. |
| path\_pattern | Path pattern of the ordered cache behavior that serves the pages from the origin. |
<!-- END_TF_DOCS -->