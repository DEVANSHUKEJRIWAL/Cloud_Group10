# =============================================================================
# Phase 4: Testing and Monitoring (spec §6.4)
# Owner: Subiksha
#
#   CloudWatch dashboard (enpm818n-dashboard)
#     |-- ASG:  CPU, memory (CWAgent), desired vs in-service instances  [stress test proof]
#     |-- ALB:  request count, 5xx error rate, response codes, latency, healthy hosts
#     |-- RDS:  CPU, connections, read/write IOPS + latency, freeable memory
#     |-- WAF:  allowed vs blocked requests
#     |-- CDN:  CloudFront requests, error rates, bytes (only when enable_cdn = true)
#     `-- alarm status for every enpm818n-* alarm (Phase 1 scaling + Phase 3 + Phase 4)
#
#   CloudTrail (enpm818n-cloudtrail)
#     |-- all regions, management events, log file validation on
#     |-- logs -> private S3 bucket (enpm818n-cloudtrail-<acct>)
#     `-- logs -> CloudWatch Logs -> metric filter -> enpm818n-security-events alarm
#
#   AWS Budgets (enpm818n-monthly-budget)
#     `-- email to alert_email at 80% actual and 100% forecasted monthly spend
#
# Everything here is gated by enable_monitoring (default false), same pattern as
# Phase 2's enable_https and Phase 3's enable_cdn, so a normal `terraform apply`
# stays unchanged until the deployer turns it on.
#
# Variables and outputs live in this file (not variables.tf / outputs.tf), same as
# cdn.tf, so merging phase-4 doesn't conflict with the shared files.
# =============================================================================

# ---------------------------------------------------------------- variables --

variable "enable_monitoring" {
  description = "Create the Phase 4 CloudWatch dashboard, CloudTrail trail, its S3 bucket and log group, the security events alarm and the monthly budget."
  type        = bool
  default     = false
}

variable "cloudtrail_retention_days" {
  description = "How long CloudTrail logs are kept in S3 and CloudWatch Logs. Short on purpose to keep storage cost near $0."
  type        = number
  default     = 30
}

variable "budget_limit_usd" {
  description = "Monthly cost limit for enpm818n-monthly-budget, in USD. Alerts go to alert_email (shared with Phase 3)."
  type        = number
  default     = 25
}

variable "security_events_threshold" {
  description = "enpm818n-security-events alarm fires when this many denied write API calls / failed console logins happen in 5 minutes."
  type        = number
  default     = 1
}

# ------------------------------------------------------------------- locals --

locals {
  monitoring_count = var.enable_monitoring ? 1 : 0

  trail_name     = "enpm818n-cloudtrail"
  trail_arn      = "arn:aws:cloudtrail:${var.aws_region}:${data.aws_caller_identity.current.account_id}:trail/${local.trail_name}"
  dashboard_name = "enpm818n-dashboard"

  security_metric_namespace = "enpm818n/CloudTrail"
  security_metric_name      = "enpm818n-security-events"

  # Dimension values reused across dashboard widgets.
  asg_name   = aws_autoscaling_group.asg.name
  alb_suffix = aws_lb.alb.arn_suffix
  tg_suffix  = aws_lb_target_group.tg.arn_suffix
  rds_id     = aws_db_instance.rds.identifier
  waf_name   = aws_wafv2_web_acl.alb.name

  # null when Phase 3 is off; the CloudFront widgets are dropped in that case.
  cdn_id = one(aws_cloudfront_distribution.cdn[*].id)

  # Phase 3 alarms and the Phase 4 alarm only exist when their flags are on, so the
  # splats return empty lists instead of failing.
  dashboard_alarm_arns = concat(
    [
      aws_cloudwatch_metric_alarm.cpu_high.arn,
      aws_cloudwatch_metric_alarm.cpu_low.arn,
      aws_cloudwatch_metric_alarm.mem_high.arn,
      aws_cloudwatch_metric_alarm.mem_low.arn,
    ],
    aws_cloudwatch_metric_alarm.latency[*].arn,
    aws_cloudwatch_metric_alarm.error_rate_cdn[*].arn,
    aws_cloudwatch_metric_alarm.error_rate_alb[*].arn,
    aws_cloudwatch_metric_alarm.security_events[*].arn,
  )
}

# ----------------------------------------------------- CloudTrail S3 bucket --

resource "aws_s3_bucket" "cloudtrail" {
  count         = local.monitoring_count
  bucket        = "enpm818n-cloudtrail-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # lets the nightly `terraform destroy` remove a non-empty bucket

  tags = {
    Name = "enpm818n-cloudtrail-bucket"
  }
}

resource "aws_s3_bucket_public_access_block" "cloudtrail" {
  count                   = local.monitoring_count
  bucket                  = aws_s3_bucket.cloudtrail[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "cloudtrail" {
  count  = local.monitoring_count
  bucket = aws_s3_bucket.cloudtrail[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Encryption at rest (spec §3: encrypt sensitive data at rest).
resource "aws_s3_bucket_server_side_encryption_configuration" "cloudtrail" {
  count  = local.monitoring_count
  bucket = aws_s3_bucket.cloudtrail[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Old logs are deleted automatically so the bucket never grows past a few MB.
resource "aws_s3_bucket_lifecycle_configuration" "cloudtrail" {
  count  = local.monitoring_count
  bucket = aws_s3_bucket.cloudtrail[0].id

  rule {
    id     = "enpm818n-cloudtrail-expire"
    status = "Enabled"

    filter {}

    expiration {
      days = var.cloudtrail_retention_days
    }
  }
}

# Only this trail may write to the bucket; plain-HTTP access is denied.
data "aws_iam_policy_document" "cloudtrail_bucket" {
  count = local.monitoring_count

  statement {
    sid       = "AWSCloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.cloudtrail[0].arn]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid       = "AWSCloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.cloudtrail[0].arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.cloudtrail[0].arn, "${aws_s3_bucket.cloudtrail[0].arn}/*"]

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

resource "aws_s3_bucket_policy" "cloudtrail" {
  count      = local.monitoring_count
  bucket     = aws_s3_bucket.cloudtrail[0].id
  policy     = data.aws_iam_policy_document.cloudtrail_bucket[0].json
  depends_on = [aws_s3_bucket_public_access_block.cloudtrail]
}

# ------------------------------------------------- CloudTrail -> CloudWatch --
# Sending the trail to CloudWatch Logs is what lets us alarm on security events
# (S3 alone is just storage).

resource "aws_cloudwatch_log_group" "cloudtrail" {
  count             = local.monitoring_count
  name              = "/aws/cloudtrail/enpm818n"
  retention_in_days = var.cloudtrail_retention_days

  tags = {
    Name = "enpm818n-cloudtrail-logs"
  }
}

data "aws_iam_policy_document" "cloudtrail_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cloudtrail_cw" {
  count              = local.monitoring_count
  name               = "enpm818n-cloudtrail-cw-role"
  assume_role_policy = data.aws_iam_policy_document.cloudtrail_assume.json

  tags = {
    Name = "enpm818n-cloudtrail-cw-role"
  }
}

resource "aws_iam_role_policy" "cloudtrail_cw" {
  count = local.monitoring_count
  name  = "enpm818n-cloudtrail-cw-policy"
  role  = aws_iam_role.cloudtrail_cw[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.cloudtrail[0].arn}:*"
    }]
  })
}

# --------------------------------------------------------------- CloudTrail --
# Spec: "Set up AWS CloudTrail for security event logging."
# Management events only. The first copy of management events is free, so this
# trail costs nothing beyond a few cents of S3 / CloudWatch Logs storage.

resource "aws_cloudtrail" "main" {
  count                         = local.monitoring_count
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.cloudtrail[0].id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  cloud_watch_logs_group_arn = "${aws_cloudwatch_log_group.cloudtrail[0].arn}:*"
  cloud_watch_logs_role_arn  = aws_iam_role.cloudtrail_cw[0].arn

  tags = {
    Name = local.trail_name
  }

  depends_on = [
    aws_s3_bucket_policy.cloudtrail,
    aws_iam_role_policy.cloudtrail_cw,
  ]
}

# Denied API calls and failed console sign-ins (based on the CIS benchmark filters).
# Only write calls count (readOnly = false): IAM users opening console pages they
# can't see (Billing, IAM, ...) cause a stream of denied Describe/List/Get calls,
# which would make the alarm fire all the time. A denied create/modify/delete, or
# a failed login, is rare and worth an email, so the threshold can stay at 1.
resource "aws_cloudwatch_log_metric_filter" "security_events" {
  count          = local.monitoring_count
  name           = "enpm818n-security-events"
  log_group_name = aws_cloudwatch_log_group.cloudtrail[0].name
  pattern        = "{ ((($.errorCode = \"*UnauthorizedOperation\") || ($.errorCode = \"AccessDenied*\")) && ($.readOnly IS FALSE)) || (($.eventName = \"ConsoleLogin\") && ($.errorMessage = \"Failed authentication\")) }"

  metric_transformation {
    name          = local.security_metric_name
    namespace     = local.security_metric_namespace
    value         = "1"
    default_value = "0"
  }
}

# Emails through the Phase 3 enpm818n-alerts topic when it exists (enable_cdn = true);
# otherwise the alarm still shows on the dashboard, just without an email.
resource "aws_cloudwatch_metric_alarm" "security_events" {
  count               = local.monitoring_count
  alarm_name          = "enpm818n-security-events"
  alarm_description   = "${var.security_events_threshold}+ denied write API calls or failed console logins in 5 minutes (from CloudTrail)"
  namespace           = local.security_metric_namespace
  metric_name         = local.security_metric_name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.security_events_threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = aws_sns_topic.alerts[*].arn
  ok_actions    = aws_sns_topic.alerts[*].arn

  tags = {
    Name = "enpm818n-security-events"
  }
}

# ------------------------------------------------------------------- budget --
# Spec: "Use AWS Cost Explorer to analyze expenses." Budgets is the alerting side of
# that: one email when real spend passes 80% of the limit, another as soon as AWS
# forecasts the month will go over. Budgets itself is free (no budget actions used).
# No email = budget is still created and visible in the console, just without alerts.

resource "aws_budgets_budget" "monthly" {
  count        = local.monitoring_count
  name         = "enpm818n-monthly-budget"
  budget_type  = "COST"
  limit_amount = format("%.1f", var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [
      for n in [
        { type = "ACTUAL", threshold = 80 },
        { type = "FORECASTED", threshold = 100 },
      ] : n if var.alert_email != ""
    ]

    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_email_addresses = [var.alert_email]
    }
  }

  tags = {
    Name = "enpm818n-monthly-budget"
  }
}

# ---------------------------------------------------------------- dashboard --
# Spec: "Configure CloudWatch Dashboards for monitoring CPU utilization, error
# rates, and request counts." Layout is a 24-column grid, top to bottom in the
# order we'd walk through it during the stress test demo.

locals {
  dashboard_widgets = [
    {
      type = "text", x = 0, y = 0, width = 24, height = 2
      properties = {
        markdown = "## ENPM818N Group 10: e-commerce health\nASG scales out at **${aws_cloudwatch_metric_alarm.cpu_high.threshold}% CPU** or **${aws_cloudwatch_metric_alarm.mem_high.threshold}% memory** (${aws_autoscaling_group.asg.min_size} to ${aws_autoscaling_group.asg.max_size} instances). Latency alarm at **${var.latency_threshold_seconds * 1000} ms**, error rate alarm at **${var.error_rate_threshold_percent}% 5xx**."
      }
    },

    # ---- Auto Scaling (stress test proof)
    {
      type = "metric", x = 0, y = 2, width = 12, height = 6
      properties = {
        title  = "ASG CPU utilization (%)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        metrics = [
          ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", local.asg_name, { stat = "Average", label = "Average" }],
          ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", local.asg_name, { stat = "Maximum", label = "Max" }],
        ]
        yAxis       = { left = { min = 0, max = 100 } }
        annotations = { horizontal = [{ value = aws_cloudwatch_metric_alarm.cpu_high.threshold, label = "scale out (enpm818n-cpu-high)" }] }
      }
    },
    {
      type = "metric", x = 12, y = 2, width = 12, height = 6
      properties = {
        title  = "ASG memory used (%, CWAgent)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        metrics = [
          ["CWAgent", "mem_used_percent", "AutoScalingGroupName", local.asg_name, { stat = "Average", label = "Average" }],
        ]
        yAxis       = { left = { min = 0, max = 100 } }
        annotations = { horizontal = [{ value = aws_cloudwatch_metric_alarm.mem_high.threshold, label = "scale out (enpm818n-custom-mem-high)" }] }
      }
    },
    {
      type = "metric", x = 0, y = 8, width = 12, height = 6
      properties = {
        title  = "ASG instances (desired vs in service)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Maximum"
        metrics = [
          ["AWS/AutoScaling", "GroupDesiredCapacity", "AutoScalingGroupName", local.asg_name, { label = "Desired" }],
          ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", local.asg_name, { label = "In service" }],
        ]
        yAxis = { left = { min = 0, max = aws_autoscaling_group.asg.max_size + 1 } }
      }
    },
    {
      type = "metric", x = 12, y = 8, width = 12, height = 6
      properties = {
        title  = "ALB request count (per minute)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Sum"
        metrics = [
          ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.alb_suffix, { label = "Requests" }],
        ]
      }
    },

    # ---- ALB errors and latency
    {
      type = "metric", x = 0, y = 14, width = 12, height = 6
      properties = {
        title  = "ALB 5xx error rate (%)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        metrics = [
          [{ expression = "IF(m1 > 0, 100 * (FILL(m2, 0) + FILL(m3, 0)) / m1, 0)", label = "5xx error rate (%)", id = "e1" }],
          ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.alb_suffix, { id = "m1", stat = "Sum", visible = false }],
          ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", local.alb_suffix, { id = "m2", stat = "Sum", visible = false }],
          ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.alb_suffix, { id = "m3", stat = "Sum", visible = false }],
        ]
        yAxis       = { left = { min = 0 } }
        annotations = { horizontal = [{ value = var.error_rate_threshold_percent, label = "alarm threshold" }] }
      }
    },
    {
      type = "metric", x = 12, y = 14, width = 12, height = 6
      properties = {
        title  = "ALB response codes (per minute)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Sum"
        metrics = [
          ["AWS/ApplicationELB", "HTTPCode_Target_2XX_Count", "LoadBalancer", local.alb_suffix, { label = "2xx (app)" }],
          ["AWS/ApplicationELB", "HTTPCode_Target_4XX_Count", "LoadBalancer", local.alb_suffix, { label = "4xx (app)" }],
          ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", local.alb_suffix, { label = "5xx (app)" }],
          ["AWS/ApplicationELB", "HTTPCode_ELB_4XX_Count", "LoadBalancer", local.alb_suffix, { label = "4xx (ALB, includes WAF 403s)" }],
          ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.alb_suffix, { label = "5xx (ALB)" }],
        ]
      }
    },
    {
      type = "metric", x = 0, y = 20, width = 12, height = 6
      properties = {
        title  = "ALB target response time (seconds)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        metrics = [
          ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.alb_suffix, { stat = "Average", label = "Average" }],
          ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.alb_suffix, { stat = "p95", label = "p95" }],
        ]
        yAxis       = { left = { min = 0 } }
        annotations = { horizontal = [{ value = var.latency_threshold_seconds, label = "latency alarm" }] }
      }
    },
    {
      type = "metric", x = 12, y = 20, width = 12, height = 6
      properties = {
        title  = "Target group hosts"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Maximum"
        metrics = [
          ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", local.tg_suffix, "LoadBalancer", local.alb_suffix, { label = "Healthy" }],
          ["AWS/ApplicationELB", "UnHealthyHostCount", "TargetGroup", local.tg_suffix, "LoadBalancer", local.alb_suffix, { label = "Unhealthy" }],
        ]
        yAxis = { left = { min = 0, max = aws_autoscaling_group.asg.max_size + 1 } }
      }
    },

    # ---- RDS under load (spec: monitor RDS performance under heavy queries)
    {
      type = "metric", x = 0, y = 26, width = 8, height = 6
      properties = {
        title  = "RDS CPU utilization (%)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Average"
        metrics = [
          ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.rds_id, { label = "CPU" }],
        ]
        yAxis = { left = { min = 0, max = 100 } }
      }
    },
    {
      type = "metric", x = 8, y = 26, width = 8, height = 6
      properties = {
        title  = "RDS database connections"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Maximum"
        metrics = [
          ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", local.rds_id, { label = "Connections" }],
        ]
      }
    },
    {
      type = "metric", x = 16, y = 26, width = 8, height = 6
      properties = {
        title  = "RDS read / write IOPS"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Average"
        metrics = [
          ["AWS/RDS", "ReadIOPS", "DBInstanceIdentifier", local.rds_id, { label = "Read" }],
          ["AWS/RDS", "WriteIOPS", "DBInstanceIdentifier", local.rds_id, { label = "Write" }],
        ]
      }
    },
    {
      type = "metric", x = 0, y = 32, width = 8, height = 6
      properties = {
        title  = "RDS read / write latency (seconds)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Average"
        metrics = [
          ["AWS/RDS", "ReadLatency", "DBInstanceIdentifier", local.rds_id, { label = "Read" }],
          ["AWS/RDS", "WriteLatency", "DBInstanceIdentifier", local.rds_id, { label = "Write" }],
        ]
      }
    },
    {
      type = "metric", x = 8, y = 32, width = 8, height = 6
      properties = {
        title  = "RDS freeable memory (bytes)"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Minimum"
        metrics = [
          ["AWS/RDS", "FreeableMemory", "DBInstanceIdentifier", local.rds_id, { label = "Freeable memory" }],
        ]
      }
    },

    # ---- Security
    {
      type = "metric", x = 16, y = 32, width = 8, height = 6
      properties = {
        title  = "WAF allowed vs blocked requests"
        region = var.aws_region
        view   = "timeSeries"
        period = 60
        stat   = "Sum"
        metrics = [
          ["AWS/WAFV2", "AllowedRequests", "WebACL", local.waf_name, "Region", var.aws_region, "Rule", "ALL", { label = "Allowed" }],
          ["AWS/WAFV2", "BlockedRequests", "WebACL", local.waf_name, "Region", var.aws_region, "Rule", "ALL", { label = "Blocked" }],
        ]
      }
    },
    {
      type = "metric", x = 0, y = 38, width = 8, height = 6
      properties = {
        title  = "CloudTrail security events (per 5 min)"
        region = var.aws_region
        view   = "timeSeries"
        period = 300
        stat   = "Sum"
        metrics = [
          [local.security_metric_namespace, local.security_metric_name, { label = "Denied write calls / failed logins" }],
        ]
        annotations = { horizontal = [{ value = var.security_events_threshold, label = "alarm threshold" }] }
      }
    },
    {
      type = "alarm", x = 8, y = 38, width = 16, height = 6
      properties = {
        title  = "Alarm status"
        alarms = local.dashboard_alarm_arns
      }
    },
  ]

  # Phase 3 CloudFront metrics, only added when the distribution exists.
  # CloudFront publishes to us-east-1 with Region = Global.
  cdn_widgets = [for w in local.cdn_widget_defs : w if local.cdn_id != null]

  cdn_widget_defs = [
    {
      type = "metric", x = 0, y = 44, width = 8, height = 6
      properties = {
        title  = "CloudFront requests"
        region = "us-east-1"
        view   = "timeSeries"
        period = 60
        stat   = "Sum"
        metrics = [
          ["AWS/CloudFront", "Requests", "DistributionId", local.cdn_id, "Region", "Global", { label = "Requests" }],
        ]
      }
    },
    {
      type = "metric", x = 8, y = 44, width = 8, height = 6
      properties = {
        title  = "CloudFront error rates (%)"
        region = "us-east-1"
        view   = "timeSeries"
        period = 60
        stat   = "Average"
        metrics = [
          ["AWS/CloudFront", "5xxErrorRate", "DistributionId", local.cdn_id, "Region", "Global", { label = "5xx" }],
          ["AWS/CloudFront", "4xxErrorRate", "DistributionId", local.cdn_id, "Region", "Global", { label = "4xx" }],
        ]
        annotations = { horizontal = [{ value = var.error_rate_threshold_percent, label = "5xx alarm" }] }
      }
    },
    {
      type = "metric", x = 16, y = 44, width = 8, height = 6
      properties = {
        title  = "CloudFront bytes downloaded"
        region = "us-east-1"
        view   = "timeSeries"
        period = 60
        stat   = "Sum"
        metrics = [
          ["AWS/CloudFront", "BytesDownloaded", "DistributionId", local.cdn_id, "Region", "Global", { label = "Bytes" }],
        ]
      }
    },
  ]
}

resource "aws_cloudwatch_dashboard" "main" {
  count          = local.monitoring_count
  dashboard_name = local.dashboard_name

  dashboard_body = jsonencode({
    widgets = concat(local.dashboard_widgets, local.cdn_widgets)
  })
}

# ------------------------------------------------------------------- outputs --

output "dashboard_url" {
  description = "Console link to the Phase 4 CloudWatch dashboard"
  value       = var.enable_monitoring ? "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards/dashboard/${local.dashboard_name}" : null
}

output "cloudtrail_name" {
  description = "CloudTrail trail recording management events in all regions"
  value       = var.enable_monitoring ? aws_cloudtrail.main[0].name : null
}

output "cloudtrail_bucket_name" {
  description = "S3 bucket holding CloudTrail log files (AWSLogs/<acct>/CloudTrail/...)"
  value       = var.enable_monitoring ? aws_s3_bucket.cloudtrail[0].bucket : null
}

output "budget_name" {
  description = "AWS Budgets monthly cost budget (alerts to alert_email)"
  value       = var.enable_monitoring ? aws_budgets_budget.monthly[0].name : null
}

output "phase4_alarm_names" {
  description = "Phase 4 CloudWatch alarms"
  value       = var.enable_monitoring ? [aws_cloudwatch_metric_alarm.security_events[0].alarm_name] : []
}
