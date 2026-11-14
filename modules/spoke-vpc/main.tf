# A small private-only VPC: two subnets, no internet path, SSM reachable
# through interface endpoints, and one test instance serving HTTP on port 80.

terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

locals {
  subnets = { for i, k in keys(var.azs) : k => cidrsubnet(var.cidr, 8, 10 + i) }
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.name}-vpc"
  }
}

resource "aws_subnet" "private" {
  for_each = local.subnets

  vpc_id            = aws_vpc.this.id
  cidr_block        = each.value
  availability_zone = var.azs[each.key]

  tags = {
    Name = "${var.name}-private-${each.key}"
    Tier = "private"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${var.name}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${var.name}-default-sg-locked"
  }
}

# ---------------------------------------------------------------------------
# Workload security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "workload" {
  name        = "${var.name}-workload-sg"
  description = "Test workload: HTTP and ICMP from internal networks only"
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "${var.name}-workload-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  for_each = toset(var.internal_cidrs)

  security_group_id = aws_security_group.workload.id
  description       = "HTTP from ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "icmp" {
  for_each = toset(var.internal_cidrs)

  security_group_id = aws_security_group.workload.id
  description       = "ICMP from ${each.value}"
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "https_endpoints" {
  security_group_id = aws_security_group.workload.id
  description       = "HTTPS to the VPC interface endpoints"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.cidr
}

resource "aws_vpc_security_group_egress_rule" "http" {
  for_each = toset(var.internal_cidrs)

  security_group_id = aws_security_group.workload.id
  description       = "HTTP to ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "icmp" {
  for_each = toset(var.internal_cidrs)

  security_group_id = aws_security_group.workload.id
  description       = "ICMP to ${each.value}"
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = each.value
}

# ---------------------------------------------------------------------------
# Interface endpoints so Session Manager works with no internet access
# ---------------------------------------------------------------------------

resource "aws_security_group" "endpoints" {
  name        = "${var.name}-endpoints-sg"
  description = "Interface endpoints: HTTPS from inside the VPC"
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "${var.name}-endpoints-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  security_group_id = aws_security_group.endpoints.id
  description       = "HTTPS from the VPC"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.cidr
}

resource "aws_vpc_endpoint" "ssm" {
  for_each = toset(["ssm", "ssmmessages", "ec2messages"])

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  # One AZ keeps the lab cheap; production would use every AZ.
  subnet_ids         = [aws_subnet.private["a"].id]
  security_group_ids = [aws_security_group.endpoints.id]

  tags = {
    Name = "${var.name}-${each.key}-endpoint"
  }
}

# ---------------------------------------------------------------------------
# Test instance
# ---------------------------------------------------------------------------

resource "aws_instance" "test" {
  ami                    = var.ami
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private["a"].id
  iam_instance_profile   = var.instance_profile
  vpc_security_group_ids = [aws_security_group.workload.id]

  user_data = templatefile("${path.module}/userdata.sh.tftpl", {
    name = var.name
  })

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    encrypted   = true
  }

  tags = {
    Name = "${var.name}-test"
  }

  lifecycle {
    ignore_changes = [ami]
  }

  depends_on = [aws_vpc_endpoint.ssm]
}
