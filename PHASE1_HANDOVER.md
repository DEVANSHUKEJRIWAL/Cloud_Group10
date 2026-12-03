# Phase 1 — Infrastructure Setup (Handover)

**Goal:** Establish the foundational AWS network (VPC, subnets), database (RDS MySQL), compute (EC2 Auto Scaling Group), and load balancing (ALB) infrastructure. Ensure the application is deployed automatically and scales based on CPU and custom memory metrics.

All Phase 1 code is organized into modular Terraform files in the `terraform/` directory, utilizing a shared S3 backend (`enpm818n-tfstate-648749259112`) for state management.

---

## ✅ Implementation status

| Spec item (§6.1) | File(s) | Status |
| --- | --- | --- |
| Custom VPC, 2 Public & 2 Private Subnets, IGW | `terraform/vpc.tf` | **Ready** |
| Security Groups (ALB → EC2 → RDS) | `terraform/security_groups.tf` | **Ready** |
| RDS MySQL 8.0 (Multi-AZ flag, KMS encryption) | `terraform/rds.tf` | **Ready** |
| ALB + Target Group + HTTP:80 Listener | `terraform/alb_asg.tf` | **Ready** |
| IAM Role & Profile (CloudWatch Agent) | `terraform/iam.tf` | **Ready** |
| Auto Scaling Group (Desired 1, Max 3) | `terraform/alb_asg.tf` | **Ready** |
| Auto Scaling Policies & CloudWatch Alarms (CPU & Mem) | `terraform/cloudwatch.tf` | **Ready** |
| Pre-install App, Apache, PHP, `stress-ng`, CWAgent | `scripts/setup-ami.sh` | **Requires AMI Build** |
| Terraform Variables & Shared State Backend | `variables.tf`, `providers.tf` | **Ready** |

**Extras & Architecture Decisions:**

* EC2 instances are placed in **public subnets** (`map_public_ip_on_launch = true`) to avoid NAT Gateway charges, while RDS remains strictly in **private subnets**.
* The `enpm818n-alb-sg` already allows inbound TCP `443` so Phase 2 won't need to modify the ALB security group for HTTPS.
* The `enpm818n-rds-sg` strictly allows TCP `3306` *only* from the EC2 security group.
* The database credentials and endpoint are dynamically injected into `/etc/enpm818n/db.env` via the Launch Template `user_data` script, keeping them out of the GitHub repo.

---

## Deployer runbook (Phase 1 part)

Run these steps in order to stand up the base infrastructure.

**Step 1 — Build the Custom AMI (`enpm818n-ecommerce-ami`)**
Before Terraform can launch the ASG, the base image must exist.

1. Launch a temporary Ubuntu 24.04 instance in `us-east-1` (public subnet, assign public IP).
2. Copy `scripts/setup-ami.sh` to the instance and execute it as root (`sudo bash setup-ami.sh`). This installs Apache, PHP, `stress-ng`, the CloudWatch agent, and clones the e-commerce repo.
3. Stop the instance, create an Image (AMI) named exactly **`enpm818n-ecommerce-ami`**. Terminate the temporary instance once the AMI is available.

**Step 2 — Terraform Apply**

```bash
cd terraform
terraform init
terraform plan -out tf.plan
terraform apply tf.plan

```

*Note: You will be prompted to enter `db_password` securely, or you can pass it via a `terraform.tfvars` file.*

**Step 3 — Verification**
Run `terraform output alb_url` and open the URL in your browser. Verify that the e-commerce platform loads and you can perform basic CRUD operations (view products, add to cart).

---

## Proof to capture (Phase 1 report section)

1. **VPC & Networking:** Screenshot the VPC map showing `enpm818n-vpc` with its public and private subnets, and the Route Tables directing `0.0.0.0/0` to the IGW.
2. **Security Groups:** Screenshot the RDS Security Group inbound rules showing port 3306 restricted solely to the `enpm818n-ec2-sg` ID.
3. **Database Security:** Screenshot the `enpm818n-rds` configuration page showing **Encryption: Enabled** (KMS) and the Multi-AZ configuration.
4. **App Functionality:** Screenshot the web application successfully loading via the ALB DNS name. Show a product being added or user login to prove database connectivity.
5. **CloudWatch Alarms:** Screenshot the CloudWatch > Alarms console showing all four alarms: `enpm818n-cpu-high`, `enpm818n-cpu-low`, `enpm818n-custom-mem-high`, and `enpm818n-custom-mem-low`.
6. **Stress Test & ASG Scale-out:**
* SSH into the running EC2 instance and run: `stress-ng --cpu 4 --vm 2 --vm-bytes 1G --timeout 300s`
* Screenshot the CPU or Memory CloudWatch metric spiking.
* Screenshot the Auto Scaling Group Activity History showing instances scaling from 1 up to 3.



---

## Notes for other phases

* **Phase 2 (HTTPS/WAF):** The ALB currently only has an HTTP port 80 listener. You will need to add the port 443 HTTPS listener and modify the port 80 listener to *redirect* to 443 in `alb_asg.tf`. The Security Group is already pre-configured to allow 443 inbound.
* **Phase 2 (IAM Conflict Warning):** Phase 1 created the `enpm818n-ec2-cw-profile` in `iam.tf`. If you are writing IAM code for Phase 2, ensure you reference this existing profile or import it rather than re-creating it and triggering an `EntityAlreadyExists` error.
* **Phase 2 (DB SSL):** The base `connect.php` baked into the AMI currently uses a plaintext `new mysqli(...)`. When you enable `require_secure_transport` on RDS, you must rebuild the AMI with your updated SSL connection logic.
* **Pre-Demo Multi-AZ:** By default, the `multi_az` variable in `variables.tf` is set to `false` to save costs during development. We will flip this to `true` and run `terraform apply` right before the final presentation.

---

## Cost notes (for the cost-analysis section)

* **Compute:** EC2 `t3.micro` instances and RDS `db.t3.micro` fall under or near free-tier limits, keeping baseline costs negligible.
* **Load Balancing:** The ALB incurs a constant hourly charge (~$0.0225/hr) plus LCU usage.
* **Networking:** By putting EC2 instances in public subnets, we avoided the steep fixed cost of a NAT Gateway (~$32/month).
* **KMS:** The AWS managed KMS key used for RDS at-rest encryption costs ~$1/month.

---

## Phase 2 inputs (Handover table)

These outputs from Phase 1 are your starting blocks for Phase 2:

| Input | Reference in Terraform | Notes for Phase 2 |
| --- | --- | --- |
| ALB ID / ARN | `aws_lb.alb.arn` | Attach your WAF (`aws_wafv2_web_acl_association`) to this ARN. |
| Target Group ARN | `aws_lb_target_group.tg.arn` | Point your new HTTPS:443 listener to this existing TG. |
| ALB Security Group | `aws_security_group.alb.id` | Port 443 is already open; no SG modifications required. |
| RDS Instance | `aws_db_instance.rds` | Attach your new parameter group (`require_secure_transport = 1`) here. |
| IAM Profile | `aws_iam_instance_profile.ec2_cw_profile` | Already attached to the Launch Template. |