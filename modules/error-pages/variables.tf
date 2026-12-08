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
  description = "Stylesheet that replaces the bundled neutral light and dark tokens (string); null keeps them. It sets the custom properties --bg, --surface, --text, --muted, --border, --accent, --on-accent and --focus on :root, and optionally --font-body, --font-display and --radius."
  type        = string
  default     = null

  validation {
    condition     = var.theme_css == null || !strcontains(try(lower(var.theme_css), ""), "</")
    error_message = "theme_css must not contain a closing tag, because it is inlined in a style element."
  }
}

variable "status_url" {
  description = "Extra link on the page to a status page (string), a path starting with / or an https:// URL; null shows none."
  type        = string
  default     = null

  validation {
    condition     = var.status_url == null || can(regex("^(/($|[^/\\\\\\s])|https://[^/\\s])\\S*$", var.status_url))
    error_message = "status_url must be a path starting with a single / or an https:// URL, so the link cannot be a script, plaintext or protocol-relative URL."
  }
}

variable "suite" {
  description = "Suite bar above the card (object): the suite's name and its home url, a path starting with / or an https:// URL; null shows no bar."
  type = object({
    name = string
    url  = string
  })
  default = null

  validation {
    condition     = var.suite == null || can(regex("^(/($|[^/\\\\\\s])|https://[^/\\s])\\S*$", var.suite.url))
    error_message = "The suite url must be a path starting with a single / or an https:// URL, so the link cannot be a script, plaintext or protocol-relative URL."
  }

  validation {
    condition     = var.suite == null || try(length(var.suite.name) > 0, false)
    error_message = "The suite needs a name, because the bar shows it."
  }
}

variable "suite_css" {
  description = "The suite kit stylesheet (string), inlined when suite is set; its first line must be /* suite-kit 1 */."
  type        = string
  default     = null

  validation {
    condition     = var.suite_css == null || startswith(var.suite_css, "/* suite-kit 1 */")
    error_message = "suite_css must start with the line /* suite-kit 1 */, because that line names the kit version these pages are written for."
  }

  validation {
    condition     = var.suite == null || var.suite_css != null
    error_message = "suite_css is required when suite is set, because the suite bar and the card take their styles from the kit."
  }

  validation {
    condition     = var.suite_css == null || !strcontains(try(lower(var.suite_css), ""), "</style")
    error_message = "suite_css must not contain </style, because it is inlined in a style element."
  }
}

variable "icon_svg" {
  description = "SVG markup served at /_errors/icon.svg as the favicon and the suite bar's mark (string); null shows neither."
  type        = string
  default     = null

  validation {
    condition     = var.icon_svg == null || !can(regex("(?i)<([\\w.-]+:)?(script|foreignObject)|javascript:|\\son\\w+\\s*=", var.icon_svg))
    error_message = "icon_svg must not contain a script, a foreignObject or an event handler attribute, because the file is served from the application's origin."
  }
}

variable "fonts" {
  description = "Web fonts served from /_errors/fonts/ and declared on the pages (list of objects); theme_css names the families it uses."
  type = list(object({
    family       = string
    weight       = number
    woff2_base64 = string
  }))
  default  = []
  nullable = false

  validation {
    condition     = alltrue([for font in var.fonts : can(regex("^[A-Za-z0-9 ._-]{1,40}$", font.family))])
    error_message = "Every fonts family must be 1 to 40 letters, digits, spaces, dots, underscores and hyphens, because it is written into a stylesheet and a file name."
  }

  validation {
    condition     = alltrue([for font in var.fonts : contains([100, 200, 300, 400, 500, 600, 700, 800, 900], font.weight)])
    error_message = "Every fonts weight must be a multiple of 100 from 100 to 900, because each file declares one static weight."
  }

  validation {
    condition     = alltrue([for font in var.fonts : can(regex("^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$", font.woff2_base64)) && length(font.woff2_base64) > 0])
    error_message = "Every fonts woff2_base64 must be non-empty valid base64, because it is uploaded as the file's bytes."
  }

  validation {
    condition     = length(distinct([for font in var.fonts : "${replace(lower(font.family), "/[^a-z0-9]+/", "-")}-${font.weight}"])) == length(var.fonts)
    error_message = "No two fonts entries may share a family and weight, because they would be served from the same file."
  }
}
