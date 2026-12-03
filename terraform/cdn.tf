# =============================================================================
# Phase 3: Content Delivery and Performance Optimization (spec §6.3)
# Owner: Heet
#
#   Viewer --HTTPS--> CloudFront (enpm818n-cloudfront)
#                        |-- /assets/*                  --> S3 (private, OAC)        [cached 1 day]
#                        |-- product/user/admin images  --> ALB (uploads live on EC2) [cached 1 day]
#                        `-- everything else (PHP)      --> ALB -> WAF -> ASG         [dynamic policy]
#
# Everything here is gated by enable_cdn (default false), same pattern as Phase 2's
# enable_https / enforce_db_ssl, so a normal `terraform apply` stays unchanged.
#
#   enable_cdn=true, enable_https=false -> CloudFront uses its *.cloudfront.net cert and
#                                          talks HTTP to the ALB DNS name (works before the
#                                          domain exists; good for testing).
#   enable_cdn=true, enable_https=true  -> final setup: public hostname on CloudFront with the
#                                          Phase 2 ACM cert, HTTPS to the origin hostname (ALB).
#
# Variables and outputs live in this file (not variables.tf / outputs.tf) on purpose, so
# merging phase-3 doesn't conflict with other phases appending to those shared files.
# =============================================================================

# ---------------------------------------------------------------- variables --

variable "enable_cdn" {
  description = "Create the Phase 3 CloudFront distribution, S3 static bucket, CloudWatch alarms and SNS topic."
  type        = bool
  default     = false
}

variable "alert_email" {
  description = "Email subscribed to enpm818n-alerts (latency / 5xx alarms). Must confirm the AWS email after each apply. Empty = no subscription."
  type        = string
  default     = ""
}

variable "cdn_price_class" {
  description = "CloudFront price class. PriceClass_100 = US/Canada/Europe edges only (cheapest)."
  type        = string
  default     = "PriceClass_100"
}

variable "latency_threshold_seconds" {
  description = "enpm818n-latency alarm threshold on ALB TargetResponseTime (spec: 500 ms)."
  type        = number
  default     = 0.5
}

variable "error_rate_threshold_percent" {
  description = "enpm818n-errorrates alarm threshold for 5xx responses as a percent of requests (spec: 1%)."
  type        = number
  default     = 1
}

# ------------------------------------------------------------------- locals --

data "aws_caller_identity" "current" {}

locals {
  cdn_count = var.enable_cdn ? 1 : 0

  alb_origin_id = "enpm818n-alb-origin"
  s3_origin_id  = "enpm818n-s3-origin"

  # With HTTPS on, CloudFront reaches the ALB by the origin hostname (covered by the
  # Phase 2 cert SAN). Without it, it falls back to the raw ALB DNS name over HTTP.
  alb_origin_domain = var.enable_https ? var.origin_hostname : aws_lb.alb.dns_name

  # Static files uploaded to S3. Keys mirror the URL path (assets/css/main.css), so the
  # app's existing relative links work unchanged through the /assets/* behavior.
  static_root  = "${path.module}/../app"
  static_files = var.enable_cdn ? fileset(local.static_root, "assets/**") : toset([])

  mime_types = {
    css   = "text/css"
    js    = "application/javascript"
    map   = "application/json"
    json  = "application/json"
    png   = "image/png"
    jpg   = "image/jpeg"
    jpeg  = "image/jpeg"
    gif   = "image/gif"
    svg   = "image/svg+xml"
    webp  = "image/webp"
    ico   = "image/x-icon"
    woff  = "font/woff"
    woff2 = "font/woff2"
    ttf   = "font/ttf"
    txt   = "text/plain"
    html  = "text/html"
  }

  # Uploaded images are written to the EC2 disk by the PHP app (move_uploaded_file),
  # so they can't come from S3. They still get edge-cached from the ALB.
  alb_cached_paths = [
    "/admin/product_images/*",
    "/admin/admin_images/*",
    "/users_area/user_images/*",
  ]
}

# ------------------------------------------------------- S3 static bucket --

resource "aws_s3_bucket" "static" {
  count         = local.cdn_count
  bucket        = "enpm818n-static-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # lets the nightly `terraform destroy` remove a non-empty bucket

  tags = {
    Name = "enpm818n-s3-bucket"
  }
}

resource "aws_s3_bucket_public_access_block" "static" {
  count                   = local.cdn_count
  bucket                  = aws_s3_bucket.static[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "static" {
  count  = local.cdn_count
  bucket = aws_s3_bucket.static[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Encryption at rest (spec §3: encrypt sensitive data at rest).
resource "aws_s3_bucket_server_side_encryption_configuration" "static" {
  count  = local.cdn_count
  bucket = aws_s3_bucket.static[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "static" {
  for_each = local.static_files

  bucket        = aws_s3_bucket.static[0].id
  key           = each.value
  source        = "${local.static_root}/${each.value}"
  etag          = filemd5("${local.static_root}/${each.value}")
  content_type  = lookup(local.mime_types, lower(reverse(split(".", each.value))[0]), "application/octet-stream")
  cache_control = "public, max-age=86400"
}

# Only this CloudFront distribution may read the bucket; plain-HTTP access is denied.
data "aws_iam_policy_document" "static_bucket" {
  count = local.cdn_count

  statement {
    sid       = "AllowCloudFrontOACRead"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.static[0].arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.cdn[0].arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.static[0].arn, "${aws_s3_bucket.static[0].arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "static" {
  count      = local.cdn_count
  bucket     = aws_s3_bucket.static[0].id
  policy     = data.aws_iam_policy_document.static_bucket[0].json
  depends_on = [aws_s3_bucket_public_access_block.static]
}

resource "aws_cloudfront_origin_access_control" "s3" {
  count                             = local.cdn_count
  name                              = "enpm818n-s3-oac"
  description                       = "CloudFront -> enpm818n static bucket (SigV4)"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# ------------------------------------------------------ CloudFront functions --

# Some pages link "./assets//js/bootstrap.bundle.js" (double slash). S3 treats that as
# a different key and would 404, so collapse repeated slashes at the edge.
resource "aws_cloudfront_function" "normalize_path" {
  count   = local.cdn_count
  name    = "enpm818n-normalize-path"
  runtime = "cloudfront-js-2.0"
  comment = "Collapse // in /assets/* URLs before hitting S3"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var request = event.request;
      request.uri = request.uri.replace(/\/{2,}/g, '/');
      return request;
    }
  EOT
}

# The cart is keyed by getIPAddress() (Client-IP, then X-Forwarded-For). Behind
# CloudFront, X-Forwarded-For becomes "viewer, edge-ip" and the edge IP can change
# between requests, which would empty the cart. Setting Client-IP to the real viewer
# IP keeps it stable (and overwrites any spoofed Client-IP header from the browser).
resource "aws_cloudfront_function" "client_ip" {
  count   = local.cdn_count
  name    = "enpm818n-client-ip"
  runtime = "cloudfront-js-2.0"
  comment = "Pass the real viewer IP to PHP as Client-IP"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var request = event.request;
      request.headers['client-ip'] = { value: event.viewer.ip };
      return request;
    }
  EOT
}

# ------------------------------------------------------------ cache policies --

data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

# Dynamic PHP pages: CloudFront only caches when the app says it's safe (Cache-Control),
# max 60s, keyed per query string + PHP session so users never see each other's pages.
# GET actions like ?add_to_cart= stay correct because PHP pages with sessions send
# no-cache. Having a real (non-zero max TTL) policy also lets CloudFront gzip/brotli HTML.
resource "aws_cloudfront_cache_policy" "dynamic" {
  count       = local.cdn_count
  name        = "enpm818n-dynamic-cache"
  comment     = "PHP pages: honor origin Cache-Control, <=60s, per session + query string"
  min_ttl     = 0
  default_ttl = 0
  max_ttl     = 60

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_gzip   = true
    enable_accept_encoding_brotli = true

    cookies_config {
      cookie_behavior = "whitelist"
      cookies {
        items = ["PHPSESSID"]
      }
    }

    headers_config {
      header_behavior = "none"
    }

    query_strings_config {
      query_string_behavior = "all"
    }
  }
}

# --------------------------------------------------- CloudFront distribution --

resource "aws_cloudfront_distribution" "cdn" {
  count           = local.cdn_count
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  price_class     = var.cdn_price_class
  comment         = "enpm818n-cloudfront"
  aliases         = var.enable_https ? [var.public_hostname] : []

  # Origin 1: ALB (dynamic PHP + uploaded images)
  origin {
    origin_id   = local.alb_origin_id
    domain_name = local.alb_origin_domain

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = var.enable_https ? "https-only" : "http-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_read_timeout      = 30
      origin_keepalive_timeout = 5
    }
  }

  # Origin 2: S3 static assets (private bucket, Origin Access Control)
  origin {
    origin_id                = local.s3_origin_id
    domain_name              = aws_s3_bucket.static[0].bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.s3[0].id
  }

  # Default: dynamic pages -> ALB. All methods (login/forms POST); all cookies, headers
  # and query strings forwarded so PHP sessions + ALB sticky cookie (AWSALB) keep working.
  default_cache_behavior {
    target_origin_id         = local.alb_origin_id
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = aws_cloudfront_cache_policy.dynamic[0].id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.client_ip[0].arn
    }
  }

  # Static CSS/JS/images -> S3, cached at the edge, gzip/brotli on.
  ordered_cache_behavior {
    path_pattern           = "/assets/*"
    target_origin_id       = local.s3_origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = data.aws_cloudfront_cache_policy.caching_optimized.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.normalize_path[0].arn
    }
  }

  # Uploaded images -> ALB, but cached at the edge like static files.
  dynamic "ordered_cache_behavior" {
    for_each = local.alb_cached_paths
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = local.alb_origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true
      cache_policy_id        = data.aws_cloudfront_cache_policy.caching_optimized.id
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = var.enable_https ? false : true
    acm_certificate_arn            = var.enable_https ? aws_acm_certificate_validation.main[0].certificate_arn : null
    ssl_support_method             = var.enable_https ? "sni-only" : null
    minimum_protocol_version       = var.enable_https ? "TLSv1.2_2021" : "TLSv1"
  }

  tags = {
    Name = "enpm818n-cloudfront"
  }
}

# ------------------------------------------------------------------ Route 53 --
# Phase 2 handover: public hostname moves ALB -> CloudFront; origin hostname stays on ALB.
# allow_overwrite takes over records that were created by hand in the console.

resource "aws_route53_record" "public_to_cdn" {
  for_each = var.enable_cdn && var.enable_https ? toset(["A", "AAAA"]) : toset([])

  zone_id         = var.route53_zone_id
  name            = var.public_hostname
  type            = each.value
  allow_overwrite = true

  alias {
    name                   = aws_cloudfront_distribution.cdn[0].domain_name
    zone_id                = aws_cloudfront_distribution.cdn[0].hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "origin_to_alb" {
  count = var.enable_cdn && var.enable_https ? 1 : 0

  zone_id         = var.route53_zone_id
  name            = var.origin_hostname
  type            = "A"
  allow_overwrite = true

  alias {
    name                   = aws_lb.alb.dns_name
    zone_id                = aws_lb.alb.zone_id
    evaluate_target_health = true
  }
}

# ---------------------------------------------------- monitoring + alerting --
# CloudFront metrics are only published in us-east-1, which is this stack's region.

resource "aws_sns_topic" "alerts" {
  count = local.cdn_count
  name  = "enpm818n-alerts"

  tags = {
    Name = "enpm818n-alerts"
  }
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count     = var.enable_cdn && var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# Spec: alarm when latency > 500 ms. ALB TargetResponseTime is free; CloudFront's
# OriginLatency needs paid "additional metrics", so the ALB metric is used.
resource "aws_cloudwatch_metric_alarm" "latency" {
  count               = local.cdn_count
  alarm_name          = "enpm818n-latency-alb"
  alarm_description   = "ALB average TargetResponseTime > ${var.latency_threshold_seconds * 1000} ms for 2 of 3 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = var.latency_threshold_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.alb.arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts[0].arn]
  ok_actions    = [aws_sns_topic.alerts[0].arn]

  tags = {
    Name = "enpm818n-latency-alb"
  }
}

# Spec: alarm + email when 5xx errors exceed 1%. CloudFront's 5xxErrorRate is already
# a percentage of all viewer requests, so no metric math needed.
resource "aws_cloudwatch_metric_alarm" "error_rate_cdn" {
  count               = local.cdn_count
  alarm_name          = "enpm818n-errorrates-cloudfront"
  alarm_description   = "CloudFront 5xx error rate > ${var.error_rate_threshold_percent}% of requests"
  namespace           = "AWS/CloudFront"
  metric_name         = "5xxErrorRate"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.error_rate_threshold_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    DistributionId = aws_cloudfront_distribution.cdn[0].id
    Region         = "Global"
  }

  alarm_actions = [aws_sns_topic.alerts[0].arn]
  ok_actions    = [aws_sns_topic.alerts[0].arn]

  tags = {
    Name = "enpm818n-errorrates-cloudfront"
  }
}

# Same 1% rule measured at the ALB (5xx from targets + ALB itself / total requests).
# Catches origin errors even if someone tests the ALB directly (e.g. Phase 4 JMeter).
resource "aws_cloudwatch_metric_alarm" "error_rate_alb" {
  count               = local.cdn_count
  alarm_name          = "enpm818n-errorrates-alb"
  alarm_description   = "ALB 5xx responses > ${var.error_rate_threshold_percent}% of requests"
  evaluation_periods  = 1
  threshold           = var.error_rate_threshold_percent
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "error_rate"
    expression  = "IF(requests > 0, 100 * (FILL(target5xx, 0) + FILL(elb5xx, 0)) / requests, 0)"
    label       = "5xx error rate (%)"
    return_data = true
  }

  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 300
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.alb.arn_suffix
      }
    }
  }

  metric_query {
    id = "target5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      period      = 300
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.alb.arn_suffix
      }
    }
  }

  metric_query {
    id = "elb5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      period      = 300
      stat        = "Sum"
      dimensions = {
        LoadBalancer = aws_lb.alb.arn_suffix
      }
    }
  }

  alarm_actions = [aws_sns_topic.alerts[0].arn]
  ok_actions    = [aws_sns_topic.alerts[0].arn]

  tags = {
    Name = "enpm818n-errorrates-alb"
  }
}

# ------------------------------------------------------------------- outputs --

output "cdn_distribution_id" {
  description = "CloudFront distribution ID (Phase 4 dashboard, cache invalidations)"
  value       = var.enable_cdn ? aws_cloudfront_distribution.cdn[0].id : null
}

output "cdn_domain_name" {
  description = "CloudFront *.cloudfront.net domain"
  value       = var.enable_cdn ? aws_cloudfront_distribution.cdn[0].domain_name : null
}

output "site_url" {
  description = "Public URL of the shop through CloudFront"
  value       = var.enable_cdn ? (var.enable_https ? "https://${var.public_hostname}" : "https://${aws_cloudfront_distribution.cdn[0].domain_name}") : null
}

output "static_bucket_name" {
  description = "S3 bucket holding /assets/* static files"
  value       = var.enable_cdn ? aws_s3_bucket.static[0].bucket : null
}

output "alerts_sns_topic_arn" {
  description = "SNS topic for latency / 5xx alarms (Phase 4 can reuse it)"
  value       = var.enable_cdn ? aws_sns_topic.alerts[0].arn : null
}

output "phase3_alarm_names" {
  description = "Phase 3 CloudWatch alarms (for the Phase 4 dashboard)"
  value = var.enable_cdn ? [
    aws_cloudwatch_metric_alarm.latency[0].alarm_name,
    aws_cloudwatch_metric_alarm.error_rate_cdn[0].alarm_name,
    aws_cloudwatch_metric_alarm.error_rate_alb[0].alarm_name,
  ] : []
}
