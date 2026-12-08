data "aws_ami" "ecommerce" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["enpm818n-ecommerce-ami"]
  }
}

resource "aws_lb" "alb" {
  name               = "enpm818n-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  tags = {
    Name = "enpm818n-alb"
  }
}

resource "aws_lb_target_group" "tg" {
  name     = "enpm818n-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  stickiness {
    type            = "lb_cookie"
    cookie_duration = 86400
    enabled         = true
  }

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name = "enpm818n-tg"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.alb.arn
  port              = 80
  protocol          = "HTTP"

  # When HTTPS is on, 80 redirects to 443; otherwise it forwards (Phase 1 behavior).
  dynamic "default_action" {
    for_each = var.enable_https ? [1] : []
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  dynamic "default_action" {
    for_each = var.enable_https ? [] : [1]
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.tg.arn
    }
  }

  tags = {
    Name = "enpm818n-alb-http-listener"
  }
}

resource "aws_lb_listener" "https" {
  count             = var.enable_https ? 1 : 0
  load_balancer_arn = aws_lb.alb.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.main[0].certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.tg.arn
  }

  tags = {
    Name = "enpm818n-alb-https-listener"
  }
}

resource "aws_launch_template" "ec2" {
  name          = "enpm818n-lt"
  image_id      = data.aws_ami.ecommerce.id
  instance_type = var.instance_type
  key_name      = var.key_name != "" ? var.key_name : null

  iam_instance_profile {
    name = var.instance_profile_name
  }

  network_interfaces {
    associate_public_ip_address = true
    security_groups             = [aws_security_group.ec2.id]
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  monitoring {
    enabled = true
  }

  user_data = base64encode(<<-EOF
    #!/usr/bin/env bash
    set -euo pipefail

    mkdir -p /etc/enpm818n
    cat > /etc/enpm818n/db.env <<'DBEOF'
    DB_HOST=${aws_db_instance.rds.address}
    DB_USER=${var.db_username}
    DB_PASS=${var.db_password}
    DB_NAME=${var.db_name}
    DBEOF
    chown root:www-data /etc/enpm818n/db.env
    chmod 0640 /etc/enpm818n/db.env

    for i in $(seq 1 30); do
      if mysql -h "${aws_db_instance.rds.address}" -u "${var.db_username}" -p"${var.db_password}" -e "SELECT 1" "${var.db_name}" >/dev/null 2>&1; then
        break
      fi
      sleep 5
    done

    TABLE_EXISTS=$(mysql -N -s -h "${aws_db_instance.rds.address}" -u "${var.db_username}" -p"${var.db_password}" -D "${var.db_name}" -e "SHOW TABLES LIKE 'products';" || true)
    if [ -z "$TABLE_EXISTS" ] && [ -f /var/www/html/Database/ecommerce_1.sql ]; then
      mysql -h "${aws_db_instance.rds.address}" -u "${var.db_username}" -p"${var.db_password}" "${var.db_name}" < /var/www/html/Database/ecommerce_1.sql
    fi

    systemctl restart amazon-cloudwatch-agent
    systemctl restart apache2
  EOF
  )

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "enpm818n-ec2"
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name = "enpm818n-ec2-volume"
    }
  }

  tags = {
    Name = "enpm818n-lt"
  }
}

resource "aws_autoscaling_group" "asg" {
  name                      = "enpm818n-asg"
  vpc_zone_identifier       = aws_subnet.public[*].id
  target_group_arns         = [aws_lb_target_group.tg.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 240
  min_size                  = 1
  max_size                  = 3
  desired_capacity          = 1

  enabled_metrics = [
    "GroupMinSize",
    "GroupMaxSize",
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupTotalInstances",
  ]

  launch_template {
    id      = aws_launch_template.ec2.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "enpm818n-asg-instance"
    propagate_at_launch = true
  }
}
