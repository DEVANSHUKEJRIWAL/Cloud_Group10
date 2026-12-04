# Phase 2: AWS WAF on the ALB — AWS Managed Rules (covers XSS + SQLi) plus one
# custom rate-based rule, with blocked requests logged to CloudWatch Logs.

resource "aws_cloudwatch_log_group" "waf" {
  name              = "aws-waf-logs-enpm818n" # WAF requires the aws-waf-logs- prefix
  retention_in_days = 3                       # ponytail: short retention to keep cost down

  tags = {
    Name = "aws-waf-logs-enpm818n"
  }
}

resource "aws_wafv2_web_acl" "alb" {
  name        = "enpm818n-waf"
  description = "enpm818n ALB protection: AWS managed rules + custom rate limit"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "aws-common"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet" # includes XSS protections
        vendor_name = "AWS"
        # SizeRestrictions_BODY blocks request bodies >8KB and can 403 admin image uploads.
        # TEST uploads after deploy; if blocked, uncomment to stop blocking on size only:
        # rule_action_override {
        #   name = "SizeRestrictions_BODY"
        #   action_to_use {
        #     count {}
        #   }
        # }
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "enpm818n-common"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "aws-sqli"
    priority = 2
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesSQLiRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "enpm818n-sqli"
      sampled_requests_enabled   = true
    }
  }

  # Custom rule (spec requires managed AND custom). ponytail: a rate limit is the
  # most useful custom rule; SQLi/XSS are already covered by the managed groups above.
  rule {
    name     = "enpm818n-rate-limit"
    priority = 3
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "FORWARDED_IP" # count per real client IP, not the CloudFront edge IP
        forwarded_ip_config {
          header_name       = "X-Forwarded-For"
          fallback_behavior = "MATCH"
        }
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "enpm818n-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "enpm818n-waf"
    sampled_requests_enabled   = true
  }

  tags = {
    Name = "enpm818n-waf"
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.alb.arn
  web_acl_arn  = aws_wafv2_web_acl.alb.arn
}

# Lets WAF deliver logs into the aws-waf-logs-enpm818n group.
data "aws_iam_policy_document" "waf_log" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.waf.arn}:*"]
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:logs:${var.aws_region}:*:*"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "waf" {
  policy_name     = "enpm818n-waf-logs"
  policy_document = data.aws_iam_policy_document.waf_log.json
}

resource "aws_wafv2_web_acl_logging_configuration" "alb" {
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
  resource_arn            = aws_wafv2_web_acl.alb.arn
  depends_on              = [aws_cloudwatch_log_resource_policy.waf]
}
