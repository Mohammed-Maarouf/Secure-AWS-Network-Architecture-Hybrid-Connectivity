# Week 3 - Route 53, health checks, Shield Advanced and Global Accelerator.
#
# Shield Standard protects every resource here automatically at no cost.
# Shield Advanced and Global Accelerator are opt-in because of their price:
#   Shield Advanced     USD 3,000/month per organisation, 1-year commitment
#   Global Accelerator  about USD 18/month fixed plus data transfer
# Firewall Manager needs an AWS Organizations admin account, so it is
# documented in docs/edge-security.md instead of deployed here.

# ---------------------------------------------------------------------------
# Private hosted zone shared by the three AWS VPCs
# ---------------------------------------------------------------------------

resource "aws_route53_zone" "internal" {
  name    = var.internal_domain
  comment = "${local.name} internal names"

  vpc {
    vpc_id = aws_vpc.app.id
  }

  vpc {
    vpc_id = module.shared_vpc.vpc_id
  }

  vpc {
    vpc_id = module.partner_vpc.vpc_id
  }
}

resource "aws_route53_record" "db" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "db.${var.internal_domain}"
  type    = "CNAME"
  ttl     = 60
  records = [aws_db_instance.db.address]
}

resource "aws_route53_record" "app" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "app.${var.internal_domain}"
  type    = "A"

  alias {
    name                   = aws_lb.app.dns_name
    zone_id                = aws_lb.app.zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "cdn" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "cdn.${var.internal_domain}"
  type    = "CNAME"
  ttl     = 300
  records = [aws_cloudfront_distribution.site.domain_name]
}

resource "aws_route53_record" "shared_service" {
  count = var.enable_privatelink ? 1 : 0

  zone_id = aws_route53_zone.internal.zone_id
  name    = "svc.${var.internal_domain}"
  type    = "CNAME"
  ttl     = 60
  records = [aws_vpc_endpoint.partner_to_shared[0].dns_entry[0].dns_name]
}

# ---------------------------------------------------------------------------
# Health checks and a failover record:
#   www.<zone> -> ALB while it is healthy, otherwise the CloudFront static site
# ---------------------------------------------------------------------------

resource "aws_route53_health_check" "alb" {
  fqdn              = aws_lb.app.dns_name
  port              = 80
  type              = "HTTP"
  resource_path     = "/"
  failure_threshold = 3
  request_interval  = 30

  tags = {
    Name = "${local.name}-alb-health"
  }
}

resource "aws_route53_health_check" "cloudfront" {
  fqdn              = aws_cloudfront_distribution.site.domain_name
  port              = 443
  type              = "HTTPS"
  resource_path     = "/index.html"
  failure_threshold = 3
  request_interval  = 30
  enable_sni        = true

  tags = {
    Name = "${local.name}-cloudfront-health"
  }
}

resource "aws_route53_record" "www_primary" {
  zone_id         = aws_route53_zone.internal.zone_id
  name            = "www.${var.internal_domain}"
  type            = "CNAME"
  ttl             = 30
  records         = [aws_lb.app.dns_name]
  set_identifier  = "primary-alb"
  health_check_id = aws_route53_health_check.alb.id

  failover_routing_policy {
    type = "PRIMARY"
  }
}

resource "aws_route53_record" "www_secondary" {
  zone_id         = aws_route53_zone.internal.zone_id
  name            = "www.${var.internal_domain}"
  type            = "CNAME"
  ttl             = 30
  records         = [aws_cloudfront_distribution.site.domain_name]
  set_identifier  = "secondary-cloudfront"
  health_check_id = aws_route53_health_check.cloudfront.id

  failover_routing_policy {
    type = "SECONDARY"
  }
}

# ---------------------------------------------------------------------------
# Optional: Shield Advanced
# ---------------------------------------------------------------------------

resource "aws_shield_protection" "this" {
  for_each = var.enable_shield_advanced ? {
    alb        = aws_lb.app.arn
    cloudfront = aws_cloudfront_distribution.site.arn
    nat_eip    = "arn:${local.partition}:ec2:${var.region}:${local.account_id}:eip-allocation/${aws_eip.nat.id}"
  } : {}

  name         = "${local.name}-${each.key}"
  resource_arn = each.value
}

# ---------------------------------------------------------------------------
# Optional: Global Accelerator in front of the ALB
# ---------------------------------------------------------------------------

resource "aws_globalaccelerator_accelerator" "app" {
  count = var.enable_global_accelerator ? 1 : 0

  name            = "${local.name}-ga"
  ip_address_type = "IPV4"
  enabled         = true
}

resource "aws_globalaccelerator_listener" "app" {
  count = var.enable_global_accelerator ? 1 : 0

  accelerator_arn = aws_globalaccelerator_accelerator.app[0].id
  protocol        = "TCP"

  port_range {
    from_port = 80
    to_port   = 80
  }
}

resource "aws_globalaccelerator_endpoint_group" "app" {
  count = var.enable_global_accelerator ? 1 : 0

  listener_arn          = aws_globalaccelerator_listener.app[0].id
  endpoint_group_region = var.region

  endpoint_configuration {
    endpoint_id                    = aws_lb.app.arn
    weight                         = 100
    client_ip_preservation_enabled = true
  }
}
