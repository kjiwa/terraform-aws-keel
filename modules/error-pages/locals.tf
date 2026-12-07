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

  suite_links = var.suite == null ? [] : concat([{ name = "Home", url = var.suite.url }], var.suite.apps)

  # Terraform has no HTML escaper; "&" goes first so later entities survive.
  html = {
    for raw in distinct([
      for value in concat(
        [var.title, var.status_url, var.current_app, try(var.suite.name, null)],
        local.suite_links[*].name,
        local.suite_links[*].url,
      ) : value if value != null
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
      name       = local.html[var.suite.name]
      url        = local.html[var.suite.url]
      menu_label = var.current_app == null ? "Apps" : local.html[var.current_app]
      links = [
        for index, link in local.suite_links : {
          name    = local.html[link.name]
          url     = local.html[link.url]
          current = index > 0 && link.name == var.current_app
        }
      ]
    }
  }
}
