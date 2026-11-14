# Week 2 - spoke VPCs, VPC peering, and AWS PrivateLink.
#
#   shared  (10.1.0.0/16)  reached from the app VPC through the Transit Gateway;
#                          publishes an internal service over PrivateLink
#   partner (10.2.0.0/16)  reached from the app VPC through VPC peering only;
#                          consumes the shared service through a PrivateLink
#                          endpoint, with no network route to the shared VPC

module "shared_vpc" {
  source = "./modules/spoke-vpc"

  name             = "${local.name}-shared"
  cidr             = var.shared_vpc_cidr
  azs              = local.azs
  region           = var.region
  ami              = local.al2023_ami
  instance_type    = var.instance_type
  instance_profile = aws_iam_instance_profile.ec2.name
  internal_cidrs   = local.internal_cidrs
}

module "partner_vpc" {
  source = "./modules/spoke-vpc"

  name             = "${local.name}-partner"
  cidr             = var.partner_vpc_cidr
  azs              = local.azs
  region           = var.region
  ami              = local.al2023_ami
  instance_type    = var.instance_type
  instance_profile = aws_iam_instance_profile.ec2.name
  internal_cidrs   = [local.internal_supernet]
}

# ---------------------------------------------------------------------------
# VPC peering: app <-> partner. Peering is not transitive, so the partner
# cannot use it to reach the shared VPC or on-prem.
# ---------------------------------------------------------------------------

resource "aws_vpc_peering_connection" "app_partner" {
  vpc_id      = aws_vpc.app.id
  peer_vpc_id = module.partner_vpc.vpc_id
  auto_accept = true

  accepter {
    allow_remote_vpc_dns_resolution = true
  }

  requester {
    allow_remote_vpc_dns_resolution = true
  }

  tags = {
    Name = "${local.name}-app-partner-pcx"
  }
}

resource "aws_route" "app_to_partner" {
  route_table_id            = aws_route_table.app.id
  destination_cidr_block    = var.partner_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.app_partner.id
}

resource "aws_route" "partner_to_app" {
  route_table_id            = module.partner_vpc.route_table_id
  destination_cidr_block    = var.app_vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.app_partner.id
}

# ---------------------------------------------------------------------------
# PrivateLink: an internal NLB in the shared VPC is published as an endpoint
# service; the partner VPC consumes it through an interface endpoint.
# ---------------------------------------------------------------------------

resource "aws_lb" "shared_service" {
  count = var.enable_privatelink ? 1 : 0

  name               = "${local.name}-shared-nlb"
  internal           = true
  load_balancer_type = "network"
  subnets            = values(module.shared_vpc.subnet_ids)
}

resource "aws_lb_target_group" "shared_service" {
  count = var.enable_privatelink ? 1 : 0

  name        = "${local.name}-shared-tg"
  port        = 80
  protocol    = "TCP"
  vpc_id      = module.shared_vpc.vpc_id
  target_type = "instance"

  health_check {
    protocol = "TCP"
    interval = 10
  }
}

resource "aws_lb_target_group_attachment" "shared_service" {
  count = var.enable_privatelink ? 1 : 0

  target_group_arn = aws_lb_target_group.shared_service[0].arn
  target_id        = module.shared_vpc.instance_id
  port             = 80
}

resource "aws_lb_listener" "shared_service" {
  count = var.enable_privatelink ? 1 : 0

  load_balancer_arn = aws_lb.shared_service[0].arn
  port              = 80
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.shared_service[0].arn
  }
}

resource "aws_vpc_endpoint_service" "shared" {
  count = var.enable_privatelink ? 1 : 0

  acceptance_required        = false
  network_load_balancer_arns = [aws_lb.shared_service[0].arn]
  # Only principals in this account may create endpoints to the service.
  allowed_principals = ["arn:${local.partition}:iam::${local.account_id}:root"]

  tags = {
    Name = "${local.name}-shared-endpoint-service"
  }
}

resource "aws_security_group" "privatelink_consumer" {
  count = var.enable_privatelink ? 1 : 0

  name        = "${local.name}-privatelink-consumer-sg"
  description = "PrivateLink consumer endpoint: HTTP from the partner VPC"
  vpc_id      = module.partner_vpc.vpc_id

  tags = {
    Name = "${local.name}-privatelink-consumer-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "privatelink_consumer" {
  count = var.enable_privatelink ? 1 : 0

  security_group_id = aws_security_group.privatelink_consumer[0].id
  description       = "HTTP from the partner VPC"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = var.partner_vpc_cidr
}

resource "aws_vpc_endpoint" "partner_to_shared" {
  count = var.enable_privatelink ? 1 : 0

  vpc_id             = module.partner_vpc.vpc_id
  service_name       = aws_vpc_endpoint_service.shared[0].service_name
  vpc_endpoint_type  = "Interface"
  subnet_ids         = [module.partner_vpc.subnet_ids["a"]]
  security_group_ids = [aws_security_group.privatelink_consumer[0].id]

  tags = {
    Name = "${local.name}-partner-to-shared-endpoint"
  }
}
