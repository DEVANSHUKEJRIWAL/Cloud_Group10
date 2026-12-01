# Phase 2: ACM cert for HTTPS in transit. One cert, two SANs — public (ALB now /
# CloudFront in Phase 3) + origin (ALB). All gated by enable_https: nothing is created
# until the domain is registered and route53_zone_id is set.

resource "aws_acm_certificate" "main" {
  count                     = var.enable_https ? 1 : 0
  domain_name               = var.public_hostname
  subject_alternative_names = [var.origin_hostname]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = {
    Name = "enpm818n-cert"
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = var.enable_https ? {
    for dvo in aws_acm_certificate.main[0].domain_validation_options :
    dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  } : {}

  zone_id         = var.route53_zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "main" {
  count                   = var.enable_https ? 1 : 0
  certificate_arn         = aws_acm_certificate.main[0].arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}
