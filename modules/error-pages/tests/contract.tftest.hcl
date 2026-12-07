mock_provider "aws" {}

variables {
  name             = "demo"
  distribution_arn = "arn:aws:cloudfront::123456789012:distribution/EDEMO"
  title            = "Demo Service"
}

run "objects_and_origin" {
  command = apply

  assert {
    condition     = toset(keys(aws_s3_object.pages)) == toset(["502", "503", "504"])
    error_message = "One page per code 502, 503 and 504 must exist."
  }

  assert {
    condition = alltrue([
      for code, o in aws_s3_object.pages :
      o.key == "_errors/${code}.html" && o.content_type == "text/html; charset=utf-8" && o.cache_control == "no-store"
    ])
    error_message = "Pages must live at _errors/<code>.html as uncached UTF-8 HTML."
  }

  assert {
    condition     = aws_cloudfront_origin_access_control.this.origin_access_control_origin_type == "s3" && aws_cloudfront_origin_access_control.this.signing_behavior == "always" && aws_cloudfront_origin_access_control.this.signing_protocol == "sigv4"
    error_message = "The OAC must sign every S3 request with sigv4."
  }

  assert {
    condition     = alltrue([for k in ["block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets"] : aws_s3_bucket_public_access_block.this[k]])
    error_message = "All four public access blocks must be on."
  }

  assert {
    condition     = one(aws_s3_bucket_ownership_controls.this.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs must be disabled."
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "The bucket must use SSE-S3."
  }
}

run "bucket_policy" {
  command = apply

  assert {
    condition = anytrue([
      for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement :
      s.Effect == "Allow" && s.Principal.Service == "cloudfront.amazonaws.com" && s.Action == "s3:GetObject" &&
      endswith(s.Resource, "/_errors/*") && s.Condition.StringEquals["AWS:SourceArn"] == var.distribution_arn
    ])
    error_message = "CloudFront read on _errors/* must be scoped to the distribution ARN."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement :
      s.Effect == "Deny" && s.Condition.Bool["aws:SecureTransport"] == "false"
    ])
    error_message = "Plaintext transport must be denied."
  }
}

run "outputs_shape" {
  command = apply

  assert {
    condition     = output.path_pattern == "/_errors/*"
    error_message = "path_pattern must be /_errors/*."
  }

  assert {
    condition     = toset(keys(output.origin)) == toset(["id", "domain_name", "origin_access_control_id"])
    error_message = "origin must expose id, domain_name and origin_access_control_id."
  }

  assert {
    condition = toset([for r in output.custom_error_responses : r.error_code]) == toset([502, 503, 504]) && alltrue([
      for r in output.custom_error_responses :
      r.response_code == r.error_code && r.response_page_path == "/_errors/${r.error_code}.html" && r.error_caching_min_ttl == 10
    ])
    error_message = "Each custom error response keeps its status, points at its page and caches for 10 seconds."
  }
}

run "hostile_inputs_are_escaped" {
  command = apply

  variables {
    title      = "<script>x</script> & \"q\""
    status_url = "https://example.com/s?a=1&b=\"2\""
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : !strcontains(o.content, "<script") && strcontains(o.content, "&lt;script&gt;x&lt;/script&gt; &amp; &quot;q&quot;")])
    error_message = "The title must be HTML-escaped."
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "href=\"https://example.com/s?a=1&amp;b=&quot;2&quot;\"")])
    error_message = "The status URL must be HTML-escaped inside its attribute."
  }
}

run "page_structure" {
  command = apply

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      !strcontains(o.content, "http-equiv"),
      !strcontains(o.content, "reloads itself"),
      strcontains(o.content, "Try again"),
      strcontains(o.content, "<meta name=\"viewport\""),
      strcontains(o.content, "<meta name=\"color-scheme\" content=\"light dark\">"),
      strcontains(o.content, "<h1>"),
      strcontains(o.content, "var(--font-body, system-ui, sans-serif)"),
      strcontains(o.content, "href=\"/\""),
      !strcontains(o.content, "<script"),
      !strcontains(o.content, "class=\"status-link\""),
    ])])
    error_message = "Pages need the viewport and color-scheme metas, an h1 and a retry link, and no refresh, script or status link by default."
  }
}

run "theme_default" {
  command = apply

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "--bg:") && strcontains(o.content, "prefers-color-scheme: dark")])
    error_message = "Without theme_css the bundled light and dark tokens apply."
  }
}

run "theme_override" {
  command = apply

  variables {
    theme_css = ":root { --bg: #123456; }"
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "#123456") && !strcontains(o.content, "prefers-color-scheme: dark")])
    error_message = "theme_css must replace the bundled tokens."
  }
}

run "theme_cannot_close_style" {
  command = plan

  variables {
    theme_css = "</style><b>"
  }

  expect_failures = [var.theme_css]
}

run "status_url_scheme" {
  command = plan

  variables {
    status_url = "http://example.com"
  }

  expect_failures = [var.status_url]
}

run "status_url_relative_accepted" {
  command = apply

  variables {
    status_url = "/_status/"
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "href=\"/_status/\"")])
    error_message = "A path starting with / is a valid status_url."
  }
}

run "name_too_long" {
  command = plan

  variables {
    name = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz"
  }

  expect_failures = [var.name]
}

run "status_url_protocol_relative" {
  command = plan

  variables {
    status_url = "//other.example/"
  }

  expect_failures = [var.status_url]
}

run "theme_css_empty_replaces_the_bundled_tokens" {
  command = apply

  variables {
    theme_css = ""
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : !strcontains(o.content, "prefers-color-scheme: dark")])
    error_message = "An empty theme_css must not fall back to the bundled tokens."
  }
}

run "status_url_empty" {
  command = plan

  variables {
    status_url = ""
  }

  expect_failures = [var.status_url]
}
