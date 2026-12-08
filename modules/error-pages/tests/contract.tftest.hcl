mock_provider "aws" {}

variables {
  name             = "demo"
  distribution_arn = "arn:aws:cloudfront::123456789012:distribution/EDEMO"
  title            = "Demo Service"
  suite_css        = "/* suite-kit 1 */\n.kit-marker { color: red; }"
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
      strcontains(o.content, "font-family: var(--font-body)"),
      strcontains(o.content, "href=\"\">Try again</a>"),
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

run "token_names" {
  command = apply

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      strcontains(o.content, "var(--text)"),
      strcontains(o.content, "var(--on-accent)"),
      strcontains(o.content, "--text:"),
      strcontains(o.content, "--on-accent:"),
      !strcontains(o.content, "--fg"),
      !strcontains(o.content, "--accent-fg"),
    ])])
    error_message = "The page and the bundled theme must use --text and --on-accent, not --fg and --accent-fg."
  }
}

run "theme_follows_the_page_defaults" {
  command = apply

  variables {
    theme_css = ":root { --radius: 0; }"
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : length(split(":root { --radius: 0; }", o.content)) == 2 && !strcontains(split(":root { --radius: 0; }", o.content)[1], "--radius:")])
    error_message = "theme_css must come after the page's own token defaults, so it can override them."
  }
}

run "without_suite" {
  command = apply

  variables {
    suite_css = null
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      !strcontains(o.content, "<header"),
      !strcontains(o.content, "<nav"),
      !strcontains(o.content, "@font-face"),
      !strcontains(o.content, "rel=\"icon\""),
      !strcontains(o.content, "<img"),
      strcontains(o.content, "<title>Temporarily unavailable - Demo Service</title>"),
      strcontains(o.content, "class=\"gate\""),
      strcontains(o.content, "class=\"button primary\" href=\"\""),
    ])])
    error_message = "Without suite, icon_svg and fonts the page is the gate card alone, titled with the heading and the service name."
  }

  assert {
    condition     = length(aws_s3_object.icon) == 0 && length(aws_s3_object.fonts) == 0
    error_message = "No icon or font object may exist by default."
  }
}

run "suite_kit" {
  command = apply

  variables {
    suite = { name = "Example Suite", url = "https://example.com/" }
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      strcontains(o.content, "/* suite-kit 1 */\n.kit-marker { color: red; }"),
      strcontains(o.content, "<header class=\"suite-bar\">"),
      strcontains(o.content, "<a class=\"suite-home\" href=\"https://example.com/\">"),
      strcontains(o.content, "<span class=\"suite-name\">Example Suite</span>"),
      strcontains(o.content, "<title>Temporarily unavailable - Example Suite</title>"),
      strcontains(o.content, "<section class=\"gate\">\n<div class=\"gate-body\">"),
      strcontains(o.content, "<a class=\"button primary\" href=\"\">Try again</a>"),
      !strcontains(o.content, "<img"),
      !strcontains(o.content, "<script"),
    ])])
    error_message = "With suite the page inlines the kit, carries the bar and puts the card's text in a gate-body."
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      !strcontains(o.content, "<nav"),
      !strcontains(o.content, "<details"),
      !strcontains(o.content, "suite-switch"),
      !strcontains(o.content, "suite-menu"),
      !strcontains(o.content, "suite-avatar"),
      !strcontains(o.content, "navlink"),
      !strcontains(o.content, "menu-list"),
    ])])
    error_message = "The bar holds the home link alone: no switcher, menu or account control."
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      !strcontains(o.content, ".gate {"),
      !strcontains(o.content, ".button {"),
      !strcontains(o.content, ".suite-bar {"),
      length(regexall("kit-marker", o.content)) == 1,
    ])])
    error_message = "The page carries no gate, button or bar rules of its own beside the kit."
  }
}

run "suite_kit_precedes_theme" {
  command = apply

  variables {
    suite     = { name = "Example", url = "/" }
    theme_css = ":root { --radius: 0; }"
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : length(split(":root { --radius: 0; }", o.content)) == 2 && strcontains(split(":root { --radius: 0; }", o.content)[0], "kit-marker")])
    error_message = "theme_css must come after the kit, so it can override the kit's scale."
  }
}

run "suite_status_link_in_footer" {
  command = apply

  variables {
    suite      = { name = "Example", url = "/" }
    status_url = "/_status/"
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      strcontains(o.content, "</div>\n</section>\n<p class=\"gate-footer\"><a class=\"status-link\" href=\"/_status/\">Service status</a></p>\n</main>"),
      !strcontains(o.content, "gate-note"),
      !strcontains(o.content, ".gate-footer"),
    ])])
    error_message = "The status link is the gate-footer after the card, styled by the kit."
  }
}

run "status_link_in_footer" {
  command = apply

  variables {
    status_url = "/_status/"
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      strcontains(o.content, "</a>\n</section>\n<p class=\"gate-footer\"><a class=\"status-link\" href=\"/_status/\">Service status</a></p>\n</main>"),
      !strcontains(o.content, "gate-note"),
      strcontains(o.content, ".gate-footer {"),
    ])])
    error_message = "Without suite the status link is the gate-footer after the card, styled by the page."
  }
}

run "suite_escaped" {
  command = apply

  variables {
    suite = { name = "<b>&", url = "https://example.com/?a=1&b=2" }
  }

  assert {
    condition = alltrue([for o in aws_s3_object.pages : alltrue([
      !strcontains(o.content, "<b>"),
      strcontains(o.content, "&lt;b&gt;&amp;"),
      strcontains(o.content, "href=\"https://example.com/?a=1&amp;b=2\""),
    ])])
    error_message = "Suite values must be HTML-escaped."
  }
}

run "suite_url_scheme" {
  command = plan

  variables {
    suite = { name = "Example", url = "javascript:alert(1)" }
  }

  expect_failures = [var.suite]
}

run "suite_without_name" {
  command = plan

  variables {
    suite = { name = "", url = "/" }
  }

  expect_failures = [var.suite]
}

run "suite_requires_suite_css" {
  command = plan

  variables {
    suite     = { name = "Example", url = "/" }
    suite_css = null
  }

  expect_failures = [var.suite_css]
}

run "suite_css_wrong_first_line" {
  command = plan

  variables {
    suite     = { name = "Example", url = "/" }
    suite_css = "/* suite-kit 2 */\n.x {}"
  }

  expect_failures = [var.suite_css]
}

run "suite_css_not_first_line" {
  command = plan

  variables {
    suite_css = "\n/* suite-kit 1 */"
  }

  expect_failures = [var.suite_css]
}

run "suite_css_cannot_close_style" {
  command = plan

  variables {
    suite     = { name = "Example", url = "/" }
    suite_css = "/* suite-kit 1 */\n</style><b>"
  }

  expect_failures = [var.suite_css]
}

run "suite_css_ignored_without_suite" {
  command = apply

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : !strcontains(o.content, "kit-marker") && !strcontains(o.content, "suite-bar")])
    error_message = "Without suite the kit is not inlined."
  }
}

run "icon" {
  command = apply

  variables {
    icon_svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"/>"
    suite    = { name = "Example", url = "/" }
  }

  assert {
    condition     = aws_s3_object.icon[0].key == "_errors/icon.svg" && aws_s3_object.icon[0].content_type == "image/svg+xml" && aws_s3_object.icon[0].content == var.icon_svg
    error_message = "The icon must be served from _errors/icon.svg as SVG."
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "<link rel=\"icon\" href=\"/_errors/icon.svg\" type=\"image/svg+xml\">") && strcontains(o.content, "<img class=\"suite-mark\" src=\"/_errors/icon.svg\" alt=\"\"")])
    error_message = "The icon must be the favicon and the bar's mark."
  }
}

run "icon_with_script" {
  command = plan

  variables {
    icon_svg = "<svg><SCRIPT>x</SCRIPT></svg>"
  }

  expect_failures = [var.icon_svg]
}

run "icon_with_foreign_object" {
  command = plan

  variables {
    icon_svg = "<svg><foreignObject/></svg>"
  }

  expect_failures = [var.icon_svg]
}

run "icon_with_handler" {
  command = plan

  variables {
    icon_svg = "<svg onload = \"x()\"/>"
  }

  expect_failures = [var.icon_svg]
}

run "fonts" {
  command = apply

  variables {
    fonts = [
      { family = "Example Mono", weight = 400, woff2_base64 = "d09GMg==" },
      { family = "Example Mono", weight = 700, woff2_base64 = "d09GMg==" },
    ]
  }

  assert {
    condition = toset(keys(aws_s3_object.fonts)) == toset(["_errors/fonts/example-mono-400.woff2", "_errors/fonts/example-mono-700.woff2"]) && alltrue([
      for key, o in aws_s3_object.fonts : o.key == key && o.content_type == "font/woff2" && o.content_base64 == "d09GMg=="
    ])
    error_message = "Each font must be uploaded under _errors/fonts/ as font/woff2, where the bucket policy grants read."
  }

  assert {
    condition     = alltrue([for o in aws_s3_object.pages : strcontains(o.content, "@font-face { font-family: \"Example Mono\"; font-weight: 700; font-display: swap; src: url(\"/_errors/fonts/example-mono-700.woff2\") format(\"woff2\"); }")])
    error_message = "Every font needs a @font-face pointing at its file."
  }
}

run "font_family_hostile" {
  command = plan

  variables {
    fonts = [{ family = "x\"; }</style>", weight = 400, woff2_base64 = "d09GMg==" }]
  }

  expect_failures = [var.fonts]
}

run "font_weight" {
  command = plan

  variables {
    fonts = [{ family = "Example", weight = 450, woff2_base64 = "d09GMg==" }]
  }

  expect_failures = [var.fonts]
}

run "font_base64" {
  command = plan

  variables {
    fonts = [{ family = "Example", weight = 400, woff2_base64 = "not base64" }]
  }

  expect_failures = [var.fonts]
}

run "icon_svg_prefixed_script" {
  command = plan

  variables {
    icon_svg = "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:script>1</s:script></svg>"
  }

  expect_failures = [var.icon_svg]
}

run "suite_url_with_tab" {
  command = plan

  variables {
    suite = { name = "Example", url = "/\t/other.example" }
  }

  expect_failures = [var.suite]
}

run "null_fonts_means_none" {
  command = plan

  variables {
    fonts = null
  }

  assert {
    condition     = length(aws_s3_object.fonts) == 0
    error_message = "A null fonts input uploads no font."
  }
}
