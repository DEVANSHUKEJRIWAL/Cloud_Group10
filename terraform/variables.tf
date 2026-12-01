variable "aws_region" {
  description = "AWS region for all Phase 1 resources"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "CIDR block for enpm818n-vpc"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zones" {
  description = "Availability zones for multi-AZ public and private subnets"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for the two public subnets"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for the two private subnets"
  type        = list(string)
  default     = ["10.0.11.0/24", "10.0.12.0/24"]
}

variable "allowed_ssh_cidr" {
  description = "CIDR block permitted to SSH (port 22) into EC2 instances; empty disables SSH ingress"
  type        = string
  default     = ""
}

variable "instance_type" {
  description = "EC2 instance type for ASG launch template"
  type        = string
  default     = "t3.micro"
}

variable "key_name" {
  description = "EC2 key pair name for SSH access to ASG instances"
  type        = string
  default     = "enpm818n-key"
}

variable "instance_profile_name" {
  description = "IAM instance profile attached to EC2 instances for CloudWatch Agent"
  type        = string
  default     = "enpm818n-ec2-cw-profile"
}

variable "db_instance_class" {
  description = "RDS MySQL instance class"
  type        = string
  default     = "db.t3.micro"
}

variable "db_name" {
  description = "Initial MySQL database name"
  type        = string
  default     = "ecommerce_1"
}

variable "db_username" {
  description = "Master username for RDS MySQL"
  type        = string
  default     = "admin"
}

variable "db_password" {
  description = "Master password for RDS MySQL (supply via terraform.tfvars or TF_VAR_db_password)"
  type        = string
  sensitive   = true
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment for RDS (default false; flip to true before demo)"
  type        = bool
  default     = false
}

# ---- Phase 2: Securing the Application ----

# ponytail: HTTPS stays off until the .click domain is registered in the shared
# account and its Route 53 zone id is known. Flip true + set the 3 vars below, then apply.
variable "enable_https" {
  description = "Create ACM cert + 443 HTTPS listener and redirect 80->443. Requires a registered domain + route53_zone_id."
  type        = bool
  default     = false
}

variable "public_hostname" {
  description = "Public hostname served over HTTPS (ALB in Phase 2, CloudFront in Phase 3). Only used when enable_https=true."
  type        = string
  default     = ""
}

variable "origin_hostname" {
  description = "Origin hostname for the ALB, added as a cert SAN for Phase 3. Only used when enable_https=true."
  type        = string
  default     = ""
}

variable "route53_zone_id" {
  description = "Route 53 hosted zone id for ACM DNS validation. Only used when enable_https=true."
  type        = string
  default     = ""
}

# ponytail: enforcing SSL breaks the app unless the AMI already has the SSL-enabled
# connect.php + CA bundle. Rebuild the AMI first, then flip this true.
variable "enforce_db_ssl" {
  description = "Set require_secure_transport=1 on RDS so only SSL connections are accepted."
  type        = bool
  default     = false
}
