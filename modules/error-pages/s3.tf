resource "aws_s3_bucket" "this" {
  bucket = "${var.name}-error-pages"

  tags = {
    Name = "${var.name}-error-pages"
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# SSE-S3 on purpose: the objects are public error pages, and a CMK would add
# $1 a month and a CloudFront key grant for nothing they protect.
#trivy:ignore:AWS-0132
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id

  # S3 can reject concurrent bucket-level configuration calls.
  depends_on = [aws_s3_bucket_public_access_block.this]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontRead"
        Effect    = "Allow"
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.this.arn}/_errors/*"
        Principal = { Service = "cloudfront.amazonaws.com" }
        Condition = { StringEquals = { "AWS:SourceArn" = var.distribution_arn } }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.this.arn, "${aws_s3_bucket.this.arn}/*"]
        Principal = "*"
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })
}

resource "aws_s3_object" "pages" {
  for_each = local.codes

  bucket        = aws_s3_bucket.this.id
  key           = "_errors/${each.key}.html"
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-store"

  content = templatefile("${path.module}/web/page.html.tftpl", {
    title      = local.title
    heading    = each.value.heading
    text       = each.value.text
    theme_css  = local.theme_css
    status_url = local.status_url
  })
}
