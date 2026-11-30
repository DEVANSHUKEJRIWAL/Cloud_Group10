resource "aws_security_group" "alb" {
  name        = "enpm818n-alb-sg"
  description = "Allow HTTP (80) and HTTPS (443) inbound to ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from internet (Phase 2 compatibility)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "enpm818n-alb-sg"
  }
}

resource "aws_security_group" "ec2" {
  name        = "enpm818n-ec2-sg"
  description = "Allow HTTP from ALB and optional SSH from admin IP"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "HTTP from ALB security group"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  dynamic "ingress" {
    for_each = var.allowed_ssh_cidr != "" ? [var.allowed_ssh_cidr] : []
    content {
      description = "SSH access for verification and stress testing"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "enpm818n-ec2-sg"
  }
}

resource "aws_security_group" "rds" {
  name        = "enpm818n-rds-sg"
  description = "Allow MySQL (3306) only from enpm818n-ec2-sg"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "MySQL from EC2 security group only"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "enpm818n-rds-sg"
  }
}
