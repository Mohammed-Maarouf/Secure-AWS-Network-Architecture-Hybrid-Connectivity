# Week 4 - incident response building blocks.
#
#   * Quarantine security group: no inbound, outbound only to the SSM
#     endpoints and S3 so responders keep a forensic channel.
#   * SSM interface endpoints in the app VPC, so a quarantined instance can
#     still be reached by Session Manager without internet access.
#   * EBS evidence snapshots, created for every quarantined instance.
#   * SSM documents: one simulates a compromise (benign), one collects
#     volatile evidence and uploads it to the evidence bucket.
#
# Isolate an instance with:   terraform apply -var='quarantined_app_instances=["a"]'
# The instance keeps running (memory is preserved), loses its normal security
# group, is removed from the ALB, gains termination protection, and its root
# volume is snapshotted. See docs/ir-runbook.md.

# ---------------------------------------------------------------------------
# SSM endpoints in the app VPC
# ---------------------------------------------------------------------------

resource "aws_security_group" "app_endpoints" {
  name        = "${local.name}-app-endpoints-sg"
  description = "Interface endpoints in the app VPC: HTTPS from the VPC"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-app-endpoints-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_endpoints" {
  security_group_id = aws_security_group.app_endpoints.id
  description       = "HTTPS from the app VPC"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.app_vpc_cidr
}

resource "aws_vpc_endpoint" "app_ssm" {
  for_each = toset(["ssm", "ssmmessages", "ec2messages"])

  vpc_id              = aws_vpc.app.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [for s in aws_subnet.app : s.id]
  security_group_ids  = [aws_security_group.app_endpoints.id]

  tags = {
    Name = "${local.name}-app-${each.key}-endpoint"
  }
}

# ---------------------------------------------------------------------------
# Quarantine security group
# ---------------------------------------------------------------------------

resource "aws_security_group" "quarantine" {
  name        = "${local.name}-quarantine-sg"
  description = "IR isolation: no inbound; outbound only to SSM endpoints and S3"
  vpc_id      = aws_vpc.app.id

  tags = {
    Name = "${local.name}-quarantine-sg"
  }
}

resource "aws_vpc_security_group_egress_rule" "quarantine_ssm" {
  security_group_id            = aws_security_group.quarantine.id
  description                  = "Session Manager through the VPC endpoints"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.app_endpoints.id
}

resource "aws_vpc_security_group_egress_rule" "quarantine_s3" {
  security_group_id = aws_security_group.quarantine.id
  description       = "Evidence upload to S3 through the gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

# ---------------------------------------------------------------------------
# Evidence snapshots of quarantined instances
# ---------------------------------------------------------------------------

resource "aws_ebs_snapshot" "evidence" {
  for_each = toset(var.quarantined_app_instances)

  volume_id   = aws_instance.app[each.key].root_block_device[0].volume_id
  description = "${var.ir_case_id} evidence: root volume of ${aws_instance.app[each.key].id}"

  tags = {
    Name       = "${local.name}-${var.ir_case_id}-app-${each.key}-root"
    CaseId     = var.ir_case_id
    InstanceId = aws_instance.app[each.key].id
    Evidence   = "true"
  }
}

# ---------------------------------------------------------------------------
# SSM documents
# ---------------------------------------------------------------------------

resource "aws_ssm_document" "simulate_compromise" {
  name            = "${local.name}-SimulateCompromise"
  document_type   = "Command"
  document_format = "YAML"

  content = <<-DOC
    schemaVersion: "2.2"
    description: >-
      LAB ONLY. Generates benign indicators of compromise on the target:
      an internal port scan, SSH probes, a marker file, a persistence-style
      cron entry, and an outbound connection attempt on an unusual port.
      Nothing is exploited and no data leaves the account.
    parameters:
      ScanTargets:
        type: String
        description: Space-separated IPs to scan.
        default: "${join(" ", concat([for i in aws_instance.app : i.private_ip], [cidrhost(local.db_subnets["a"], 10), module.shared_vpc.instance_private_ip, module.partner_vpc.instance_private_ip]))}"
      SshTarget:
        type: String
        description: IP to hit with repeated SSH connection attempts.
        default: "${aws_instance.app["b"].private_ip}"
    mainSteps:
      - action: aws:runShellScript
        name: simulate
        inputs:
          timeoutSeconds: "600"
          runCommand:
            - "set -u"
            - "echo '[lab] internal port scan'"
            - "for host in {{ ScanTargets }}; do for port in 21 22 23 25 80 110 135 139 443 445 1433 3306 3389 5432 5900 6379 8080 9200; do timeout 1 bash -c \"echo > /dev/tcp/$host/$port\" 2>/dev/null && echo \"open $host:$port\"; done; done"
            - "echo '[lab] SSH probes'"
            - "for i in $(seq 1 20); do timeout 1 bash -c 'echo > /dev/tcp/{{ SshTarget }}/22' 2>/dev/null; done"
            - "echo '[lab] outbound beacon attempt on 4444 (blocked by the security group)'"
            - "timeout 3 bash -c 'echo > /dev/tcp/198.51.100.10/4444' 2>/dev/null || true"
            - "echo '[lab] marker file and persistence-style cron entry'"
            - "echo 'LAB-IOC: simulated implant' > /tmp/.lab-implant"
            - "echo '*/5 * * * * root /bin/true # LAB-IOC simulated persistence' > /etc/cron.d/lab-ioc"
            - "echo '[lab] done'"
  DOC
}

resource "aws_ssm_document" "collect_evidence" {
  name            = "${local.name}-CollectEvidence"
  document_type   = "Command"
  document_format = "YAML"

  content = <<-DOC
    schemaVersion: "2.2"
    description: >-
      Collects volatile and system evidence from a Linux instance, hashes it,
      and uploads the archive to the write-only evidence bucket.
    parameters:
      CaseId:
        type: String
        default: "${var.ir_case_id}"
        allowedPattern: "^[A-Za-z0-9-]{1,32}$"
      Bucket:
        type: String
        default: "${aws_s3_bucket.evidence.id}"
        allowedPattern: "^[a-z0-9.-]{3,63}$"
    mainSteps:
      - action: aws:runShellScript
        name: collect
        inputs:
          timeoutSeconds: "900"
          runCommand:
            - "set -u"
            - "TOKEN=$(curl -s -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')"
            - "IID=$(curl -s -H \"X-aws-ec2-metadata-token: $TOKEN\" http://169.254.169.254/latest/meta-data/instance-id)"
            - "TS=$(date -u +%Y%m%dT%H%M%SZ)"
            - "OUT=/root/ir-{{ CaseId }}-$IID-$TS"
            - "mkdir -p $OUT && cd $OUT"
            - "date -u > 00-collected-at-utc.txt; id >> 00-collected-at-utc.txt"
            - "uname -a > system.txt; uptime >> system.txt; cat /etc/os-release >> system.txt"
            - "ps auxwwf > processes.txt"
            - "ls -la /proc/*/exe 2>/dev/null > process-binaries.txt"
            - "ss -tunap > sockets.txt"
            - "ip addr > network.txt; ip route >> network.txt; ip neigh >> network.txt; cat /etc/resolv.conf >> network.txt"
            - "who > logins.txt; last -F -n 100 >> logins.txt 2>/dev/null || true"
            - "cat /etc/passwd > passwd.txt; cat /etc/group > group.txt"
            - "ls -la /etc/cron* /var/spool/cron 2>/dev/null > cron-listing.txt; cat /etc/cron.d/* /etc/crontab 2>/dev/null > cron-content.txt"
            - "systemctl list-units --all --no-pager > systemd-units.txt; ls -la /etc/systemd/system > systemd-custom.txt"
            - "find /tmp /var/tmp /dev/shm -xdev -type f -printf '%T+ %u %m %s %p\\n' 2>/dev/null > temp-files.txt"
            - "find /tmp /var/tmp /dev/shm -xdev -type f -exec sha256sum {} + 2>/dev/null > temp-files.sha256"
            - "find / -xdev -type f -mmin -1440 -not -path '/proc/*' -not -path '/sys/*' -not -path \"$OUT/*\" 2>/dev/null | head -5000 > modified-last-24h.txt"
            - "journalctl --since '-48h' --no-pager > journal-48h.txt 2>/dev/null || true"
            - "lsmod > kernel-modules.txt"
            - "curl -s -H \"X-aws-ec2-metadata-token: $TOKEN\" http://169.254.169.254/latest/dynamic/instance-identity/document > instance-identity.json"
            - "sha256sum * > MANIFEST.sha256"
            - "cd / && tar czf $OUT.tar.gz -C $(dirname $OUT) $(basename $OUT)"
            - "sha256sum $OUT.tar.gz | tee $OUT.tar.gz.sha256"
            - "aws s3 cp $OUT.tar.gz s3://{{ Bucket }}/evidence/{{ CaseId }}/$IID/ --region ${var.region}"
            - "aws s3 cp $OUT.tar.gz.sha256 s3://{{ Bucket }}/evidence/{{ CaseId }}/$IID/ --region ${var.region}"
  DOC
}
