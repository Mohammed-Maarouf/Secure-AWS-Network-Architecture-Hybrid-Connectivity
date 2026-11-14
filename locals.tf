data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  name       = "${var.project}-${var.environment}"
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  al2023_ami = nonsensitive(data.aws_ssm_parameter.al2023.value)

  default_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }

  # Two availability zones, addressed everywhere by the keys "a" and "b".
  az_keys = ["a", "b"]
  azs     = { for i, k in local.az_keys : k => data.aws_availability_zones.available.names[i] }

  # Subnet/CIDR plan for the app VPC (10.0.0.0/16 by default):
  #   public  10.0.0.0/24  10.0.1.0/24   ALB, NAT gateway
  #   app     10.0.10.0/24 10.0.11.0/24  EC2 web tier, TGW and Client VPN ENIs
  #   db      10.0.20.0/24 10.0.21.0/24  RDS, no route to the internet
  public_subnets = { for i, k in local.az_keys : k => cidrsubnet(var.app_vpc_cidr, 8, i) }
  app_subnets    = { for i, k in local.az_keys : k => cidrsubnet(var.app_vpc_cidr, 8, 10 + i) }
  db_subnets     = { for i, k in local.az_keys : k => cidrsubnet(var.app_vpc_cidr, 8, 20 + i) }

  # Every AWS-side VPC lives inside 10.0.0.0/8; on-prem is separate.
  internal_supernet = "10.0.0.0/8"
  internal_cidrs    = [local.internal_supernet, var.onprem_cidr]

  db_port = 3306

  enable_s2s_vpn = var.enable_transit_gateway && var.enable_site_to_site_vpn
}
