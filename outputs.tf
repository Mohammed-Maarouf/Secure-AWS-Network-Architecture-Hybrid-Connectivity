output "region" {
  value = var.region
}

# ---------------------------------------------------------------------------
# Week 1
# ---------------------------------------------------------------------------

output "subnet_plan" {
  description = "CIDR plan of the app VPC."
  value = {
    vpc    = var.app_vpc_cidr
    public = local.public_subnets
    app    = local.app_subnets
    db     = local.db_subnets
  }
}

output "alb_url" {
  description = "Public URL of the application load balancer."
  value       = "http://${aws_lb.app.dns_name}"
}

output "app_instances" {
  description = "App instance IDs and private IPs. Connect with: aws ssm start-session --target <id>"
  value       = { for k, i in aws_instance.app : k => { id = i.id, private_ip = i.private_ip } }
}

output "rds_endpoint" {
  description = "RDS endpoint (private). The password is in Secrets Manager."
  value       = aws_db_instance.db.address
}

output "rds_master_secret_arn" {
  description = "Secrets Manager ARN holding the RDS master password."
  value       = try(aws_db_instance.db.master_user_secret[0].secret_arn, null)
}

# ---------------------------------------------------------------------------
# Week 2
# ---------------------------------------------------------------------------

output "spoke_instances" {
  description = "Test instances in the shared and partner VPCs."
  value = {
    shared  = { id = module.shared_vpc.instance_id, private_ip = module.shared_vpc.instance_private_ip }
    partner = { id = module.partner_vpc.instance_id, private_ip = module.partner_vpc.instance_private_ip }
  }
}

output "privatelink_endpoint_dns" {
  description = "DNS name the partner VPC uses to reach the shared service over PrivateLink."
  value       = var.enable_privatelink ? aws_vpc_endpoint.partner_to_shared[0].dns_entry[0].dns_name : null
}

output "transit_gateway_id" {
  value = var.enable_transit_gateway ? aws_ec2_transit_gateway.hub[0].id : null
}

output "site_to_site_vpn" {
  description = "VPN connection and the strongSwan simulator."
  value = local.enable_s2s_vpn ? {
    vpn_id                = aws_vpn_connection.onprem[0].id
    tunnel1_outside_ip    = aws_vpn_connection.onprem[0].tunnel1_address
    tunnel2_outside_ip    = aws_vpn_connection.onprem[0].tunnel2_address
    customer_gateway_ip   = aws_eip.onprem_vpn[0].public_ip
    strongswan_instance   = aws_instance.onprem_vpn[0].id
    strongswan_private_ip = aws_instance.onprem_vpn[0].private_ip
  } : null
}

output "client_vpn_endpoint_id" {
  value = var.enable_client_vpn ? aws_ec2_client_vpn_endpoint.this[0].id : null
}

output "client_vpn_config" {
  description = "OpenVPN profile with the client certificate embedded. Save with: terraform output -raw client_vpn_config > lab.ovpn"
  sensitive   = true
  value = var.enable_client_vpn ? join("\n", [
    "client",
    "dev tun",
    "proto udp",
    "remote ${trimprefix(aws_ec2_client_vpn_endpoint.this[0].dns_name, "*.")} 443",
    "remote-random-hostname",
    "resolv-retry infinite",
    "nobind",
    "remote-cert-tls server",
    "cipher AES-256-GCM",
    "verb 3",
    "reneg-sec 0",
    "<ca>",
    trimspace(tls_self_signed_cert.vpn_ca[0].cert_pem),
    "</ca>",
    "<cert>",
    trimspace(tls_locally_signed_cert.vpn["client"].cert_pem),
    "</cert>",
    "<key>",
    trimspace(tls_private_key.vpn["client"].private_key_pem),
    "</key>",
    "",
  ]) : null
}

# ---------------------------------------------------------------------------
# Week 3
# ---------------------------------------------------------------------------

output "cloudfront_url" {
  value = "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "site_bucket" {
  value = aws_s3_bucket.site.id
}

output "web_acls" {
  value = {
    cloudfront = aws_wafv2_web_acl.cloudfront.arn
    alb        = aws_wafv2_web_acl.regional.arn
  }
}

output "private_zone" {
  value = {
    zone_id = aws_route53_zone.internal.zone_id
    names   = ["app.${var.internal_domain}", "www.${var.internal_domain}", "db.${var.internal_domain}", "cdn.${var.internal_domain}", "svc.${var.internal_domain}"]
  }
}

output "global_accelerator_ips" {
  value = var.enable_global_accelerator ? aws_globalaccelerator_accelerator.app[0].ip_sets[0].ip_addresses : null
}

# ---------------------------------------------------------------------------
# Week 4
# ---------------------------------------------------------------------------

output "logs_bucket" {
  value = aws_s3_bucket.logs.id
}

output "evidence_bucket" {
  value = aws_s3_bucket.evidence.id
}

output "athena" {
  value = {
    workgroup = aws_athena_workgroup.network.name
    database  = aws_glue_catalog_database.network.name
    table     = aws_glue_catalog_table.flow_logs.name
    queries   = [for q in aws_athena_named_query.this : q.name]
  }
}

output "mirror_sensor_instance" {
  value = var.enable_traffic_mirroring ? aws_instance.sensor[0].id : null
}

output "ssm_documents" {
  value = {
    simulate_compromise = aws_ssm_document.simulate_compromise.name
    collect_evidence    = aws_ssm_document.collect_evidence.name
  }
}

output "evidence_snapshots" {
  value = { for k, s in aws_ebs_snapshot.evidence : k => s.id }
}

output "dashboard_url" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards:name=${aws_cloudwatch_dashboard.network.dashboard_name}"
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
