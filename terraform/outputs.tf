output "vpc_id" {
  description = "ID of enpm818n-vpc"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of the private subnets"
  value       = aws_subnet.private[*].id
}

output "alb_dns_name" {
  description = "DNS name of the Application Load Balancer"
  value       = aws_lb.alb.dns_name
}

output "alb_url" {
  description = "HTTP URL of the Application Load Balancer"
  value       = "http://${aws_lb.alb.dns_name}"
}

output "rds_endpoint" {
  description = "RDS MySQL endpoint (host:port)"
  value       = aws_db_instance.rds.endpoint
}

output "rds_address" {
  description = "RDS MySQL hostname"
  value       = aws_db_instance.rds.address
}

output "asg_name" {
  description = "Name of the Auto Scaling Group"
  value       = aws_autoscaling_group.asg.name
}

output "ami_id" {
  description = "ID of the custom enpm818n-ecommerce-ami used by the launch template"
  value       = data.aws_ami.ecommerce.id
}

output "waf_web_acl_arn" {
  description = "ARN of the WAF web ACL fronting the ALB"
  value       = aws_wafv2_web_acl.alb.arn
}

output "acm_certificate_arn" {
  description = "ACM cert ARN (null until enable_https=true) — hand to Phase 3 CloudFront"
  value       = var.enable_https ? aws_acm_certificate_validation.main[0].certificate_arn : null
}
