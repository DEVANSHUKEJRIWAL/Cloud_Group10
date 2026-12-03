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
  storage_encrypted       = true
  db_name                 = var.db_name
  username                = var.db_username
  password                = var.db_password
  db_subnet_group_name    = aws_db_subnet_group.rds.name
  vpc_security_group_ids  = [aws_security_group.rds.id]
  publicly_accessible     = false
  multi_az                = var.multi_az
  backup_retention_period = 1
  skip_final_snapshot     = true
  deletion_protection     = false

  tags = {
    Name = "enpm818n-rds"
  }
}
