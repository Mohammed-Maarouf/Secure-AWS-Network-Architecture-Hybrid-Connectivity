# Week 2 - Transit Gateway hub-and-spoke with segmented route tables.
#
# Default association and propagation are disabled; every attachment is
# placed in its own route table by hand, so reachability is explicit:
#
#   TGW route table   associated with   can reach
#   ---------------   ---------------   -------------------------------
#   app               app VPC           shared VPC, on-prem (static)
#   shared            shared VPC        app VPC only
#   onprem            Site-to-Site VPN  app VPC only
#
# Shared <-> on-prem is blocked at the hub. The database subnets have no TGW
# route at all, so on-prem cannot reach RDS even though the hub would allow it.

resource "aws_ec2_transit_gateway" "hub" {
  count = var.enable_transit_gateway ? 1 : 0

  description                     = "${local.name} hub"
  amazon_side_asn                 = 64512
  default_route_table_association = "disable"
  default_route_table_propagation = "disable"
  dns_support                     = "enable"
  vpn_ecmp_support                = "enable"

  tags = {
    Name = "${local.name}-tgw"
  }
}

resource "aws_ec2_transit_gateway_vpc_attachment" "app" {
  count = var.enable_transit_gateway ? 1 : 0

  transit_gateway_id                              = aws_ec2_transit_gateway.hub[0].id
  vpc_id                                          = aws_vpc.app.id
  subnet_ids                                      = [for s in aws_subnet.app : s.id]
  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false

  tags = {
    Name = "${local.name}-tgw-attach-app"
  }
}

resource "aws_ec2_transit_gateway_vpc_attachment" "shared" {
  count = var.enable_transit_gateway ? 1 : 0

  transit_gateway_id                              = aws_ec2_transit_gateway.hub[0].id
  vpc_id                                          = module.shared_vpc.vpc_id
  subnet_ids                                      = values(module.shared_vpc.subnet_ids)
  transit_gateway_default_route_table_association = false
  transit_gateway_default_route_table_propagation = false

  tags = {
    Name = "${local.name}-tgw-attach-shared"
  }
}

resource "aws_ec2_transit_gateway_route_table" "this" {
  for_each = var.enable_transit_gateway ? toset(["app", "shared", "onprem"]) : toset([])

  transit_gateway_id = aws_ec2_transit_gateway.hub[0].id

  tags = {
    Name = "${local.name}-tgw-rt-${each.key}"
  }
}

resource "aws_ec2_transit_gateway_route_table_association" "app" {
  count = var.enable_transit_gateway ? 1 : 0

  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.app[0].id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.this["app"].id
}

resource "aws_ec2_transit_gateway_route_table_association" "shared" {
  count = var.enable_transit_gateway ? 1 : 0

  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.shared[0].id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.this["shared"].id
}

# The app VPC's CIDR is propagated to the shared and on-prem tables.
resource "aws_ec2_transit_gateway_route_table_propagation" "app" {
  for_each = var.enable_transit_gateway ? toset(local.enable_s2s_vpn ? ["shared", "onprem"] : ["shared"]) : toset([])

  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.app[0].id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.this[each.key].id
}

# The shared VPC's CIDR is propagated to the app table only.
resource "aws_ec2_transit_gateway_route_table_propagation" "shared_to_app" {
  count = var.enable_transit_gateway ? 1 : 0

  transit_gateway_attachment_id  = aws_ec2_transit_gateway_vpc_attachment.shared[0].id
  transit_gateway_route_table_id = aws_ec2_transit_gateway_route_table.this["app"].id
}

# ---------------------------------------------------------------------------
# VPC route table entries pointing at the hub
# ---------------------------------------------------------------------------

resource "aws_route" "app_to_shared" {
  count = var.enable_transit_gateway ? 1 : 0

  route_table_id         = aws_route_table.app.id
  destination_cidr_block = var.shared_vpc_cidr
  transit_gateway_id     = aws_ec2_transit_gateway.hub[0].id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.app]
}

resource "aws_route" "app_to_onprem" {
  count = local.enable_s2s_vpn ? 1 : 0

  route_table_id         = aws_route_table.app.id
  destination_cidr_block = var.onprem_cidr
  transit_gateway_id     = aws_ec2_transit_gateway.hub[0].id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.app]
}

# The shared VPC sends all internal traffic to the hub; the hub decides.
resource "aws_route" "shared_to_hub" {
  for_each = var.enable_transit_gateway ? toset(local.internal_cidrs) : toset([])

  route_table_id         = module.shared_vpc.route_table_id
  destination_cidr_block = each.value
  transit_gateway_id     = aws_ec2_transit_gateway.hub[0].id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.shared]
}
