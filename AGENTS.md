# ENPM818N Cloud Computing Final Project — Workspace Rules

## Account & Environment Context
- **AWS Account ID:** `648749259112`
- **IAM User:** `surodeep` (CLI configured in `us-east-1`)
- **Remote Terraform State Bucket:** `enpm818n-tfstate-648749259112` (key: `phase1/terraform.tfstate`, `use_lockfile = true`)
- **Application Source Repo:** `https://github.com/khilmanoj/818N-E_Commerce_Application`
- **App Stack:** PHP + MySQL (`ecommerce_1` database, schema in `Database/ecommerce_1.sql`, DB config in `/var/www/html/includes/connect.php`).

## Strict Constraints & Guardrails
1. **Naming Convention:** Every AWS resource name and `Name` tag MUST begin with lowercase `enpm818n-` (e.g., `enpm818n-vpc`, `enpm818n-alb`, `enpm818n-asg`, `enpm818n-rds`).
2. **Required CloudWatch Alarm Prefixes:** Scaling alarms MUST be named `enpm818n-cpu` (CPUUtilization) and `enpm818n-custom` (`CWAgent` `mem_used_percent`).
3. **Phase 2–4 Compatibility:**
   - Place EC2 instances in **public subnets** (`map_public_ip_on_launch = true`) to avoid NAT Gateway costs, and RDS in **private subnets**.
   - Keep inbound TCP `80` AND `443` open from `0.0.0.0/0` on `enpm818n-alb-sg` so Phase 2 HTTPS/WAF works without firewall edits.
   - Restrict `enpm818n-rds-sg` inbound TCP `3306` ONLY to `enpm818n-ec2-sg`.
   - Default `multi_az = false` on RDS via a Terraform variable so we can flip `multi_az = true` right before demo/screenshots.
4. **Security:** Never hardcode AWS credentials or RDS passwords in `.tf` files. Always gitignore `*.tfvars`, `*.tfstate*`, and `.terraform/`. Never run `terraform destroy` without explicit confirmation.

## Phase 1 Deliverables Checklist
- S3 Terraform backend + GitHub repo setup
- Custom Ubuntu 24.04 AMI (`enpm818n-ecommerce-ami`) with Apache2 (`index.php` prioritized in `dir.conf`), PHP + `php-mysql`, `mysql-client`, `stress-ng`, Amazon CloudWatch Agent (`mem_used_percent`), and the e-commerce app in `/var/www/html/`
- Terraform modules in `terraform/` (`providers.tf`, `variables.tf`, `vpc.tf`, `security_groups.tf`, `rds.tf`, `alb_asg.tf`, `cloudwatch.tf`, `outputs.tf`)
- RDS MySQL 8.0 (`ecommerce_1` imported from `Database/ecommerce_1.sql` with `products`, `users`, `orders` tables)
- Verified CRUD operations via ALB DNS and verified ASG scale-out (1 to 3 instances) under `stress-ng`
