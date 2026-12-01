resource "aws_kms_key" "rds" {
  description         = "enpm818n RDS at-rest encryption key"
  enable_key_rotation = true

  tags = {
    Name = "enpm818n-rds-kms"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/enpm818n-rds"
  target_key_id = aws_kms_key.rds.key_id
}

# Phase 2: enforce SSL in transit to the DB. The parameter only appears when
# enforce_db_ssl=true, so the group is safe to attach now and flip on after the AMI
# is rebuilt with the SSL-enabled connect.php.
resource "aws_db_parameter_group" "rds" {
  name   = "enpm818n-rds-pg"
  family = "mysql8.0"

  dynamic "parameter" {
    for_each = var.enforce_db_ssl ? [1] : []
    content {
      name  = "require_secure_transport"
      value = "1"
    }
  }

  tags = {
    Name = "enpm818n-rds-pg"
  }
}

resource "aws_db_subnet_group" "rds" {
  name       = "enpm818n-rds-subnet-group"
  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "enpm818n-rds-subnet-group"
  }
}

resource "aws_db_instance" "rds" {
  identifier              = "enpm818n-rds"
  engine                  = "mysql"
  engine_version          = "8.0"
  instance_class          = var.db_instance_class
  allocated_storage       = 20
  storage_type            = "gp3"
  db_name                 = var.db_name
  username                = var.db_username
  password                = var.db_password
  db_subnet_group_name    = aws_db_subnet_group.rds.name
  parameter_group_name    = aws_db_parameter_group.rds.name
  vpc_security_group_ids  = [aws_security_group.rds.id]
  publicly_accessible     = false
  multi_az                = var.multi_az
  backup_retention_period = 1
  skip_final_snapshot     = true
  deletion_protection     = false
  storage_encrypted       = true
  kms_key_id              = aws_kms_key.rds.arn

  tags = {
    Name = "enpm818n-rds"
  }
}
