data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2_cw" {
  name               = "enpm818n-ec2-cw-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json

  tags = {
    Name = "enpm818n-ec2-cw-role"
  }
}

# Lets the CloudWatch agent publish mem_used_percent (drives the enpm818n-custom alarm)
resource "aws_iam_role_policy_attachment" "cw_agent" {
  role       = aws_iam_role.ec2_cw.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_instance_profile" "ec2_cw" {
  name = var.instance_profile_name
  role = aws_iam_role.ec2_cw.name

  tags = {
    Name = var.instance_profile_name
  }
}
