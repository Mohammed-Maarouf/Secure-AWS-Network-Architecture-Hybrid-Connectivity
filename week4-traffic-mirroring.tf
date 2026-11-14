# Week 4 - VPC Traffic Mirroring.
# A sensor instance in app subnet "a" receives a VXLAN (UDP 4789) copy of
# every packet on the chosen app instance's ENI and writes rotating pcaps to
# /var/capture. Mirroring keeps working when the source is quarantined, so
# packet capture continues through the investigation.

resource "aws_security_group" "sensor" {
  count = var.enable_traffic_mirroring ? 1 : 0

  name        = "${local.name}-sensor-sg"
  description = "Packet capture sensor: VXLAN from the app VPC, HTTPS out for SSM"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-sensor-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "sensor_vxlan" {
  count = var.enable_traffic_mirroring ? 1 : 0

  security_group_id = aws_security_group.sensor[0].id
  description       = "VXLAN mirrored traffic"
  ip_protocol       = "udp"
  from_port         = 4789
  to_port           = 4789
  cidr_ipv4         = var.app_vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "sensor_https" {
  count = var.enable_traffic_mirroring ? 1 : 0

  security_group_id = aws_security_group.sensor[0].id
  description       = "HTTPS out: SSM, packages, evidence upload"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_instance" "sensor" {
  count = var.enable_traffic_mirroring ? 1 : 0

  ami                    = local.al2023_ami
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.app["a"].id
  iam_instance_profile   = aws_iam_instance_profile.ec2.name
  vpc_security_group_ids = [aws_security_group.sensor[0].id]

  user_data = <<-EOF
    #!/bin/bash
    set -ux
    for attempt in $(seq 1 30); do dnf install -y tcpdump && break; sleep 10; done
    mkdir -p /var/capture
    cat > /etc/systemd/system/mirror-capture.service <<'UNIT'
    [Unit]
    Description=Capture VXLAN mirrored traffic
    After=network-online.target

    [Service]
    ExecStart=/usr/sbin/tcpdump -i any -nn -s 0 udp port 4789 -G 300 -W 288 -w /var/capture/mirror-%%Y%%m%%dT%%H%%M%%S.pcap
    Restart=always

    [Install]
    WantedBy=multi-user.target
    UNIT
    systemctl daemon-reload
    systemctl enable --now mirror-capture
  EOF

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  tags = {
    Name = "${local.name}-mirror-sensor"
  }

  lifecycle {
    ignore_changes = [ami]
  }

  depends_on = [aws_route.app_default, aws_network_acl_rule.tier]
}

resource "aws_ec2_traffic_mirror_target" "sensor" {
  count = var.enable_traffic_mirroring ? 1 : 0

  description          = "${local.name} packet capture sensor"
  network_interface_id = aws_instance.sensor[0].primary_network_interface_id
}

resource "aws_ec2_traffic_mirror_filter" "all" {
  count = var.enable_traffic_mirroring ? 1 : 0

  description      = "${local.name} mirror everything except Amazon DNS"
  network_services = ["amazon-dns"]
}

resource "aws_ec2_traffic_mirror_filter_rule" "all" {
  for_each = var.enable_traffic_mirroring ? toset(["ingress", "egress"]) : toset([])

  description              = "Accept all ${each.key} traffic"
  traffic_mirror_filter_id = aws_ec2_traffic_mirror_filter.all[0].id
  traffic_direction        = each.key
  rule_number              = 100
  rule_action              = "accept"
  source_cidr_block        = "0.0.0.0/0"
  destination_cidr_block   = "0.0.0.0/0"
}

resource "aws_ec2_traffic_mirror_session" "app" {
  count = var.enable_traffic_mirroring ? 1 : 0

  description              = "Mirror app-${var.mirror_source} to the sensor"
  network_interface_id     = aws_instance.app[var.mirror_source].primary_network_interface_id
  traffic_mirror_target_id = aws_ec2_traffic_mirror_target.sensor[0].id
  traffic_mirror_filter_id = aws_ec2_traffic_mirror_filter.all[0].id
  session_number           = 1
  virtual_network_id       = 4242

  depends_on = [aws_ec2_traffic_mirror_filter_rule.all]
}
