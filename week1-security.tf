# Week 1 - security groups (stateful, per workload) and network ACLs
# (stateless, per subnet tier), both written as least privilege.

# The VPC default security group is stripped of every rule so nothing can
# rely on it by accident.
resource "aws_default_security_group" "app" {
  vpc_id = aws_vpc.app.id

  tags = {
    Name = "${local.name}-default-sg-locked"
  }
}

# ---------------------------------------------------------------------------
# ALB security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb-sg"
  description = "Public ALB: HTTP in from allowed CIDRs, HTTP out to the app tier only"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-alb-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  for_each = toset(var.alb_ingress_cidrs)

  security_group_id = aws_security_group.alb.id
  description       = "HTTP from ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "HTTP to app instances"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.app.id
}

# ---------------------------------------------------------------------------
# App tier security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "app" {
  name        = "${local.name}-app-sg"
  description = "App tier: HTTP from the ALB and internal networks, no SSH (access is SSM only)"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-app-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "HTTP from the ALB"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_ingress_rule" "app_http_internal" {
  for_each = toset(local.internal_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "HTTP from ${each.value} (peering, TGW, VPN tests)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "app_icmp_internal" {
  for_each = toset(local.internal_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "ICMP from ${each.value} (connectivity tests)"
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "app_https_out" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS out: SSM, package repositories, AWS APIs"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "app_to_db" {
  security_group_id            = aws_security_group.app.id
  description                  = "MySQL to the database tier"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.db.id
}

resource "aws_vpc_security_group_egress_rule" "app_http_internal" {
  for_each = toset(local.internal_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "HTTP to ${each.value} (connectivity tests)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "app_icmp_internal" {
  for_each = toset(local.internal_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "ICMP to ${each.value} (connectivity tests)"
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = each.value
}

# ---------------------------------------------------------------------------
# Database security group: reachable from the app tier only, no egress at all.
# ---------------------------------------------------------------------------

resource "aws_security_group" "db" {
  name        = "${local.name}-db-sg"
  description = "Database tier: MySQL from the app tier only"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-db-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  description                  = "MySQL from app instances"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.app.id
}

# ---------------------------------------------------------------------------
# Network ACLs. Stateless, so return traffic (ephemeral ports) is explicit.
# Anything not listed here hits the implicit deny.
# ---------------------------------------------------------------------------

locals {
  nacl_rules = {
    public = [
      { n = 100, egress = false, proto = "tcp", cidr = "0.0.0.0/0", from = 80, to = 80 },
      { n = 110, egress = false, proto = "tcp", cidr = "0.0.0.0/0", from = 443, to = 443 },
      { n = 120, egress = false, proto = "tcp", cidr = "0.0.0.0/0", from = 1024, to = 65535 },
      { n = 100, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 80, to = 80 },
      { n = 110, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 443, to = 443 },
      { n = 120, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 1024, to = 65535 },
    ]

    app = [
      { n = 100, egress = false, proto = "tcp", cidr = local.internal_supernet, from = 80, to = 80 },
      { n = 105, egress = false, proto = "tcp", cidr = var.onprem_cidr, from = 80, to = 80 },
      { n = 110, egress = false, proto = "tcp", cidr = "0.0.0.0/0", from = 1024, to = 65535 },
      { n = 115, egress = false, proto = "tcp", cidr = var.app_vpc_cidr, from = 443, to = 443 },
      { n = 120, egress = false, proto = "icmp", cidr = local.internal_supernet, from = 0, to = 0 },
      { n = 125, egress = false, proto = "icmp", cidr = var.onprem_cidr, from = 0, to = 0 },
      { n = 130, egress = false, proto = "udp", cidr = var.app_vpc_cidr, from = 4789, to = 4789 },
      { n = 100, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 80, to = 80 },
      { n = 110, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 443, to = 443 },
      { n = 120, egress = true, proto = "tcp", cidr = var.app_vpc_cidr, from = local.db_port, to = local.db_port },
      { n = 130, egress = true, proto = "tcp", cidr = "0.0.0.0/0", from = 1024, to = 65535 },
      { n = 140, egress = true, proto = "icmp", cidr = local.internal_supernet, from = 0, to = 0 },
      { n = 145, egress = true, proto = "icmp", cidr = var.onprem_cidr, from = 0, to = 0 },
      { n = 150, egress = true, proto = "udp", cidr = var.app_vpc_cidr, from = 4789, to = 4789 },
    ]

    db = [
      { n = 100, egress = false, proto = "tcp", cidr = local.app_subnets["a"], from = local.db_port, to = local.db_port },
      { n = 110, egress = false, proto = "tcp", cidr = local.app_subnets["b"], from = local.db_port, to = local.db_port },
      { n = 100, egress = true, proto = "tcp", cidr = local.app_subnets["a"], from = 1024, to = 65535 },
      { n = 110, egress = true, proto = "tcp", cidr = local.app_subnets["b"], from = 1024, to = 65535 },
    ]
  }

  nacl_rule_map = merge([
    for tier, rules in local.nacl_rules : {
      for r in rules : "${tier}-${r.egress ? "out" : "in"}-${r.n}" => merge(r, { tier = tier })
    }
  ]...)

  nacl_subnet_ids = {
    public = [for s in aws_subnet.public : s.id]
    app    = [for s in aws_subnet.app : s.id]
    db     = [for s in aws_subnet.db : s.id]
  }
}

resource "aws_network_acl" "tier" {
  for_each = local.nacl_subnet_ids

  vpc_id     = aws_vpc.app.id
  subnet_ids = each.value

  tags = {
    Name = "${local.name}-${each.key}-nacl"
  }
}

resource "aws_network_acl_rule" "tier" {
  for_each = local.nacl_rule_map

  network_acl_id = aws_network_acl.tier[each.value.tier].id
  rule_number    = each.value.n
  egress         = each.value.egress
  protocol       = each.value.proto
  rule_action    = "allow"
  cidr_block     = each.value.cidr
  from_port      = each.value.proto == "icmp" ? null : each.value.from
  to_port        = each.value.proto == "icmp" ? null : each.value.to
  icmp_type      = each.value.proto == "icmp" ? -1 : null
  icmp_code      = each.value.proto == "icmp" ? -1 : null
}
