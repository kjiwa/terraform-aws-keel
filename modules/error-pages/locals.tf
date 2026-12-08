locals {
  codes = {
    "502" = {
      heading = "Temporarily unavailable"
      text    = "The service is restarting or cannot be reached. It usually returns within a few minutes. Try again then."
    }
    "503" = {
      heading = "Temporarily unavailable"
      text    = "The service is temporarily unavailable. Please try again in a few minutes."
    }
    "504" = {
      heading = "Temporarily unavailable"
      text    = "The service is restarting or cannot be reached. It usually returns within a few minutes. Try again then."
    }
  }

  theme_css = var.theme_css == null ? file("${path.module}/web/theme.css") : var.theme_css

  font_files = {
    for font in var.fonts :
    "_errors/fonts/${replace(lower(font.family), "/[^a-z0-9]+/", "-")}-${font.weight}.woff2" => font
  }

  # Terraform has no HTML escaper; "&" goes first so later entities survive.
  html = {
    for raw in distinct([
      for value in [var.title, var.status_url, try(var.suite.name, null), try(var.suite.url, null)] : value if value != null
    ]) :
    raw => replace(replace(replace(replace(replace(raw, "&", "&amp;"), "<", "&lt;"), ">", "&gt;"), "\"", "&quot;"), "'", "&#39;")
  }

  page = {
    title      = local.html[var.title]
    status_url = var.status_url == null ? null : local.html[var.status_url]
    theme_css  = local.theme_css
    has_icon   = var.icon_svg != null
    fonts      = [for file, font in local.font_files : { file = file, family = font.family, weight = font.weight }]
    suite = var.suite == null ? null : {
      name = local.html[var.suite.name]
      url  = local.html[var.suite.url]
    }
    suite_css = var.suite_css
  }
}
