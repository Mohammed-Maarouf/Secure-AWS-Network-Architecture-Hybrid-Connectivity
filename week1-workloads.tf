# Week 1 - workloads: SSM-managed EC2 web tier, public ALB, private RDS.
# There is no bastion host and no SSH key: shell access is Session Manager only.

# ---------------------------------------------------------------------------
# IAM role shared by every EC2 instance in the lab
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2" {
  name               = "${local.name}-ec2-ssm"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ec2_ssm_core" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2" {
  name = "${local.name}-ec2-ssm"
  role = aws_iam_role.ec2.name
}

# ---------------------------------------------------------------------------
# App instances, one per AZ, in the private app subnets
# ---------------------------------------------------------------------------

resource "aws_instance" "app" {
  for_each = local.app_subnets

  ami                  = local.al2023_ami
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.app[each.key].id
  iam_instance_profile = aws_iam_instance_profile.ec2.name

  # Incident response: listing an instance in quarantined_app_instances swaps
  # its security group for the rule-less quarantine group and protects it
  # from termination (see week4-incident-response.tf).
  vpc_security_group_ids = [
    contains(var.quarantined_app_instances, each.key) ? aws_security_group.quarantine.id : aws_security_group.app.id
  ]
  disable_api_termination = contains(var.quarantined_app_instances, each.key)

  user_data = templatefile("${path.module}/templates/app-userdata.sh.tftpl", {
    name = local.name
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

  tags = merge(
    { Name = "${local.name}-app-${each.key}" },
    {
      for k, v in { SecurityStatus = "quarantined", CaseId = var.ir_case_id } :
      k => v if contains(var.quarantined_app_instances, each.key)
    }
  )

  lifecycle {
    ignore_changes = [ami]
  }

  # nginx is installed at first boot, which needs the NAT route and the NACLs.
  depends_on = [
    aws_route.app_default,
    aws_route_table_association.app,
    aws_network_acl_rule.tier,
  ]
}

# ---------------------------------------------------------------------------
# Application Load Balancer
# ---------------------------------------------------------------------------

resource "aws_lb" "app" {
  name                       = "${local.name}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = [for s in aws_subnet.public : s.id]
  drop_invalid_header_fields = true
  enable_deletion_protection = false

  depends_on = [aws_internet_gateway.app]
}

resource "aws_lb_target_group" "app" {
  name                 = "${local.name}-app-tg"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = aws_vpc.app.id
  target_type          = "instance"
  deregistration_delay = 30

  health_check {
    path                = "/"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# Quarantined instances are taken out of rotation.
resource "aws_lb_target_group_attachment" "app" {
  for_each = {
    for k, i in aws_instance.app : k => i.id
    if !contains(var.quarantined_app_instances, k)
  }

  target_group_arn = aws_lb_target_group.app.arn
  target_id        = each.value
  port             = 80
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ---------------------------------------------------------------------------
# RDS MySQL in the isolated database subnets
# ---------------------------------------------------------------------------

resource "aws_db_subnet_group" "db" {
  name       = "${local.name}-db"
  subnet_ids = [for s in aws_subnet.db : s.id]
}

resource "aws_db_instance" "db" {
  identifier     = "${local.name}-mysql"
  engine         = "mysql"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "appdb"
  username = "dbadmin"
  # The master password is generated and rotated by Secrets Manager; it never
  # appears in the Terraform state.
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.db.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period    = 1
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  apply_immediately          = true

  # Lab settings so terraform destroy is clean.
  skip_final_snapshot = true
  deletion_protection = false
}
