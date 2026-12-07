variable "name" {
  description = "Prefix for the bucket (name-error-pages) and the origin access control (name-errors), lowercase letters, digits and hyphens (string)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$", var.name))
    error_message = "name must be 3 to 50 lowercase letters, digits and hyphens, starting and ending with a letter or digit, so the bucket name stays within 63 characters and the origin access control name within CloudFront's 64."
  }
}

variable "distribution_arn" {
  description = "ARN of the CloudFront distribution that serves the pages; the bucket policy grants read to it alone (string)."
  type        = string
}

variable "title" {
  description = "Name shown on the page, such as the service's name (string). It is HTML-escaped."
  type        = string
}

variable "theme_css" {
  description = "Stylesheet that replaces the bundled neutral light and dark tokens (string); null keeps them. It sets the custom properties --bg, --fg, --muted, --surface, --border, --accent, --accent-fg and --focus on :root."
  type        = string
  default     = null

  validation {
    condition     = var.theme_css == null || !strcontains(lower(coalesce(var.theme_css, "")), "</")
    error_message = "theme_css must not contain a closing tag, because it is inlined in a style element."
  }
}

variable "retry_seconds" {
  description = "Seconds before the page reloads itself (number)."
  type        = number
  default     = 15

  validation {
    condition     = var.retry_seconds >= 5 && var.retry_seconds <= 300
    error_message = "retry_seconds must be between 5 and 300, so the page neither hammers the origin nor stays stale."
  }
}

variable "status_url" {
  description = "Extra link on the page to a status page (string), a path starting with / or an https:// URL; null shows none."
  type        = string
  default     = null

  validation {
    condition     = var.status_url == null || can(regex("^(/|https://)", coalesce(var.status_url, "/")))
    error_message = "status_url must start with / or https://, so the link cannot be a script or plaintext URL."
  }
}
