locals {
  name = "gha-ci-lab-${var.environment}"
  fqdn = "${var.hostname}.${var.dns_zone}"
}

data "aws_vpc" "default" {
  default = true
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

data "aws_route53_zone" "lab" {
  name = var.dns_zone
}

# firewall
resource "aws_security_group" "web" {
  name        = "${local.name}-web"
  description = "${local.name}: HTTP/HTTPS from internet, no SSH (admin via SSM Session Manager)"
  vpc_id      = data.aws_vpc.default.id

  tags = { Name = "${local.name}-web" }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  #checkov:skip=CKV_AWS_260:Public web server must accept HTTP from the internet
  security_group_id = aws_security_group.web.id
  description       = "HTTP from internet"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.web.id
  description       = "HTTPS from internet"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "https_out" {
  security_group_id = aws_security_group.web.id
  description       = "HTTPS out: packages, container images, SSM"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "http_out" {
  security_group_id = aws_security_group.web.id
  description       = "HTTP out: Ubuntu package mirrors"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

# instance identity: SSM only, no SSH keys
resource "aws_iam_role" "ec2" {
  name = "${local.name}-ec2"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2" {
  name = "${local.name}-ec2"
  role = aws_iam_role.ec2.name
}

# VM
resource "aws_instance" "web" {
  #checkov:skip=CKV_AWS_126:Detailed monitoring is paid; basic 5-minute metrics are enough for staging
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  vpc_security_group_ids      = [aws_security_group.web.id]
  iam_instance_profile        = aws_iam_instance_profile.ec2.name
  ebs_optimized               = true
  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    app_image = var.app_image
    fqdn      = local.fqdn
  })

  # Checkov CKV_AWS_79: require IMDSv2 (session tokens) for instance metadata
  # metadata_options {
  #   http_endpoint               = "enabled"
  #   http_tokens                 = "required"
  #   http_put_response_hop_limit = 1
  # }

  # Checkov CKV_AWS_8: encrypt the root volume
  # root_block_device {
  #   volume_type = "gp3"
  #   volume_size = 8
  #   encrypted   = true
  # }

  lifecycle {
    ignore_changes = [ami] # a new Ubuntu AMI must not replace the VM on every plan
  }

  tags = { Name = local.name }
}

# stable public IP + DNS
resource "aws_eip" "web" {
  domain = "vpc"
  tags   = { Name = local.name }
}

resource "aws_eip_association" "web" {
  instance_id   = aws_instance.web.id
  allocation_id = aws_eip.web.id
}

resource "aws_route53_record" "web" {
  zone_id = data.aws_route53_zone.lab.zone_id
  name    = local.fqdn
  type    = "A"
  ttl     = 60
  records = [aws_eip.web.public_ip]
}