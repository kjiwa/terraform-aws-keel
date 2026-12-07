locals {
  codes = {
    "502" = {
      heading = "Temporarily unavailable"
      text    = "The service is restarting or cannot be reached. It usually returns within a few minutes."
    }
    "503" = {
      heading = "Temporarily unavailable"
      text    = "The service is temporarily unavailable. Please try again in a moment."
    }
    "504" = {
      heading = "Temporarily unavailable"
      text    = "The service is restarting or cannot be reached. It usually returns within a few minutes."
    }
  }

  theme_css = coalesce(var.theme_css, file("${path.module}/web/theme.css"))

  # Terraform has no HTML escaper; "&" goes first so later entities survive.
  title      = replace(replace(replace(replace(replace(var.title, "&", "&amp;"), "<", "&lt;"), ">", "&gt;"), "\"", "&quot;"), "'", "&#39;")
  status_url = var.status_url == null ? null : replace(replace(replace(replace(replace(var.status_url, "&", "&amp;"), "<", "&lt;"), ">", "&gt;"), "\"", "&quot;"), "'", "&#39;")
}
