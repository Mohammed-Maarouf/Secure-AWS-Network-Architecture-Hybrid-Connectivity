# Secure AWS Network Architecture & Hybrid Connectivity

This Terraform project builds the whole four-week lab with one `terraform apply`:

| Week | Topic | Files |
|------|-------|-------|
| 1 | VPC core: subnets, IGW, NAT, SSM access, EC2, ALB, RDS, security groups, NACLs | `week1-*.tf` |
| 2 | Peering, VPC endpoints, PrivateLink, Transit Gateway, Site-to-Site VPN, Client VPN | `week2-*.tf`, `modules/spoke-vpc` |
| 3 | CloudFront with a private S3 origin, WAF, Shield, Route 53 health checks and failover, Global Accelerator | `week3-*.tf` |
| 4 | Flow Logs, Athena, Traffic Mirroring, CloudWatch detection, incident response | `week4-*.tf` |

**To deploy and run the labs step by step, see [HOW-TO-OPERATE.md](HOW-TO-OPERATE.md).**

## Architecture

```mermaid
flowchart LR
  user((Internet user))
  cf[CloudFront + WAF]
  s3[(S3 site bucket<br/>private, OAC)]
  user --> cf --> s3
  user -->|HTTP| alb

  subgraph APP["App VPC 10.0.0.0/16"]
    direction TB
    subgraph PUB["Public 10.0.0-1.0/24"]
      alb[ALB + WAF]
      nat[NAT gateway]
    end
    subgraph APPT["App 10.0.10-11.0/24"]
      ec2a[EC2 app-a]
      ec2b[EC2 app-b]
      sensor[Mirror sensor]
      cvpn[Client VPN ENI]
      ssmep[SSM endpoints]
    end
    subgraph DBT["DB 10.0.20-21.0/24"]
      rds[(RDS MySQL)]
    end
    alb --> ec2a & ec2b
    ec2a & ec2b --> rds
    ec2a -. VXLAN mirror .-> sensor
  end

  tgw{{Transit Gateway}}
  subgraph SHARED["Shared VPC 10.1.0.0/16"]
    svc[Service instance]
    nlb[Internal NLB<br/>endpoint service]
    nlb --> svc
  end
  subgraph PARTNER["Partner VPC 10.2.0.0/16"]
    pinst[Partner instance]
    plep[PrivateLink endpoint]
  end
  subgraph ONPREM["Simulated on-prem 192.168.0.0/16"]
    sswan[strongSwan CGW]
  end
  laptop((Remote user))

  APP <--> tgw
  SHARED <--> tgw
  sswan <== IPsec VPN ==> tgw
  APP <-. VPC peering .-> PARTNER
  plep -. PrivateLink .-> nlb
  laptop == Client VPN mTLS ==> cvpn
```

## CIDR plan

| Network | CIDR | Purpose |
|---------|------|---------|
| App VPC | 10.0.0.0/16 | Main workload VPC |
| Public subnets a/b | 10.0.0.0/24, 10.0.1.0/24 | ALB, NAT gateway |
| App subnets a/b | 10.0.10.0/24, 10.0.11.0/24 | EC2, TGW attachment, Client VPN, SSM endpoints, mirror sensor |
| DB subnets a/b | 10.0.20.0/24, 10.0.21.0/24 | RDS, only the local route |
| Shared VPC | 10.1.0.0/16 (subnets 10.1.10.0/24, 10.1.11.0/24) | Shared services, reached through the TGW |
| Partner VPC | 10.2.0.0/16 (subnets 10.2.10.0/24, 10.2.11.0/24) | Reached through peering and PrivateLink only |
| On-prem simulator | 192.168.0.0/16 (subnet 192.168.1.0/24) | strongSwan customer gateway |
| Client VPN pool | 172.16.0.0/22 | Remote users |

Every AWS VPC sits inside 10.0.0.0/8, so one summary route covers them all.

## Security controls (least privilege)

**Security groups** (stateful, per workload; the default SG of every VPC has no rules)

| SG | Inbound | Outbound |
|----|---------|----------|
| alb | 80 from `alb_ingress_cidrs` | 80 to app SG only |
| app | 80 from ALB SG; 80 and ICMP from 10.0.0.0/8 and on-prem | 443 anywhere (SSM, packages); 3306 to db SG; 80/ICMP internal |
| db | 3306 from app SG only | none |
| quarantine | none | 443 to the SSM endpoint SG and the S3 prefix list only |
| sensor | UDP 4789 (VXLAN) from the app VPC | 443 |

No SG allows port 22 or 3389. Shell access uses Session Manager only; there is no bastion host or SSH key.

**Network ACLs** (stateless, per tier; anything not listed is denied)

| Tier | Inbound | Outbound |
|------|---------|----------|
| public | 80, 443, 1024-65535 | 80, 443, 1024-65535 |
| app | 80 and ICMP from 10.0.0.0/8 and on-prem; 443 from the VPC; 1024-65535; 4789 from the VPC | 80, 443, 1024-65535; 3306 to the VPC; ICMP internal; 4789 |
| db | 3306 from app subnets a and b | 1024-65535 to app subnets a and b |

The rest of the hardening: IMDSv2 on every instance; encrypted EBS, RDS and S3; the RDS password lives in Secrets Manager (`manage_master_user_password`), never in Terraform state; S3 buckets block public access and deny non-TLS requests; and the ALB drops invalid header fields.

## Transit Gateway segmentation (Week 2)

| TGW route table | Associated | Routes |
|-----------------|-----------|--------|
| app | app VPC | shared VPC (propagated), on-prem (static to VPN) |
| shared | shared VPC | app VPC (propagated) |
| onprem | Site-to-Site VPN | app VPC (propagated) |

The rules that follow:

* The shared VPC and on-prem cannot reach each other, even though both route 10.0.0.0/8 and 192.168.0.0/16 to the hub.
* The partner VPC reaches only the app VPC, because peering is not transitive. It reaches the shared service only through PrivateLink, which gives it no network route.
* The DB subnets have no TGW route, so on-prem can never reach RDS.
* Client VPN users may reach the app and shared VPCs and nothing else.

**Direct Connect** is not deployed because it needs a physical cross-connect. In production it would replace or back up the VPN: a DX connection with a transit VIF goes to a Direct Connect gateway, which associates with this same TGW. The Site-to-Site VPN stays as the encrypted failover path (or runs over DX as a private IP VPN for encryption in transit).

## Prerequisites

* Terraform 1.6 or newer, and AWS credentials for a lab account (`aws configure` or environment variables).
* For the test script: bash, AWS CLI v2, jq.
* The region must have at least two AZs. Defaults use `us-east-1`.

## Deploy

```bash
cp terraform.tfvars.example terraform.tfvars
```

```bash
terraform init
```

```bash
terraform apply
```

The first apply takes about 15-20 minutes; RDS, CloudFront and the Client VPN association are the slow parts. To work one week at a time, set the `enable_*` toggles to `false` and turn them on as you go.

Give the instances about 5 minutes after the apply to install packages and register with SSM. Then run:

```bash
./scripts/connectivity-test.sh
```

It runs every reachability and segmentation check through SSM Run Command, plus edge checks from your machine (WAF blocks SQLi and Log4j probes, the S3 bucket is not directly readable). It writes a Markdown table to `results/` for the test-report deliverables.

**Client VPN:**

```bash
terraform output -raw client_vpn_config > lab.ovpn
```

Import `lab.ovpn` into the AWS VPN Client or OpenVPN, then `curl http://<app private IP>`.

**Site-to-Site VPN status:**

```bash
aws ec2 describe-vpn-connections --query "VpnConnections[].VgwTelemetry"
```

Tunnel 1 should be `UP`. To test failover, open a session on the strongSwan host and run `sudo ipsec down aws-tunnel1; sudo ipsec up aws-tunnel2`.

## Week 4: detection and incident response

* **Flow logs:** all four VPCs write Parquet to S3 with Hive partitions, and Athena reads them through partition projection, so no `MSCK REPAIR` is needed. The app VPC also logs to CloudWatch for real-time metric filters.
* **Athena saved queries** (workgroup `<prefix>-network-forensics`): rejected top sources, port-scan detection, admin-port probes, egress top talkers (possible exfiltration), DB access from outside the app tier, instance timeline, segmentation violations, and an hourly baseline.
* **Alarms → SNS:** rejected-flow spike, SSH/RDP probes, DB access from non-app sources, ALB 5xx and unhealthy targets, WAF rate-limit blocks, and VPN tunnels down. An EventBridge rule alerts on any security group, NACL, route, flow log or mirror-session change.
* **Traffic Mirroring:** app instance `a` is mirrored to a sensor that writes 5-minute pcaps to `/var/capture`.
* **Simulate and respond:** see [docs/ir-runbook.md](docs/ir-runbook.md). In short:

```bash
aws ssm send-command --document-name secnet-lab-SimulateCompromise --targets Key=tag:Name,Values=secnet-lab-app-a
```

```bash
terraform apply -var='quarantined_app_instances=["a"]' -var='ir_case_id=IR-0001'
```

```bash
aws ssm send-command --document-name secnet-lab-CollectEvidence --targets Key=tag:Name,Values=secnet-lab-app-a
```

## Cost

Rough cost while running, us-east-1, all toggles on:

| Item | Approx. USD/hour |
|------|------------------|
| NAT gateway | 0.045 + data |
| ALB, NLB | 0.045 |
| 7 EC2 t3.micro + RDS db.t3.micro | 0.09 |
| 9 interface endpoints | 0.09 |
| Transit Gateway (2 VPC + 1 VPN attachments) | 0.15 |
| Site-to-Site VPN | 0.05 |
| Client VPN (association + connection) | 0.15 |
| **Total** | **about 0.65/hour, about USD 15/day** |

WAF adds about USD 15/month (2 web ACLs, 7 rules each), Route 53 health checks USD 1.50/month, and logs and Athena cost cents. Shield Advanced and Global Accelerator are off by default.

**Run `terraform destroy` when you finish a session.** If `quarantined_app_instances` is set, clear it first so termination protection is removed:

```bash
terraform apply -var='quarantined_app_instances=[]'
```

```bash
terraform destroy
```

## Deliverables map

| Deliverable | Where |
|-------------|-------|
| VPC design, subnet/CIDR plan | this README, `locals.tf`, `terraform output subnet_plan` |
| EC2/ALB/RDS deployment | `week1-workloads.tf` |
| SG/NACL rules | `week1-security.tf`, tables above |
| Architecture and hub-and-spoke diagrams | Mermaid diagram above, TGW table |
| Peering, endpoint and PrivateLink setup | `week2-spokes.tf`, `modules/spoke-vpc` |
| VPN configuration | `week2-vpn.tf`, `templates/strongswan-userdata.sh.tftpl` |
| Route table documentation | `week1-network.tf`, `week2-transit-gateway.tf`, tables above |
| Connectivity and hybrid test reports | `scripts/connectivity-test.sh` → `results/*.md` |
| CloudFront + S3 lab, WAF rule set | `week3-cloudfront.tf`, `week3-waf.tf` |
| DDoS mitigation plan, edge architecture, Route 53 design | [docs/edge-security.md](docs/edge-security.md), `week3-edge-dns.tf` |
| Flow log queries and detection use cases | `week4-athena-queries.tf`, `week4-monitoring.tf` |
| IR runbook and evidence collection notes | [docs/ir-runbook.md](docs/ir-runbook.md), `week4-incident-response.tf` |

## Improvements & fixes applied to the original Terraform

The following changes were made beyond the original Claude-generated scaffold to make the codebase fully deployable and correct:

| # | File | Change |
|---|------|--------|
| 1 | `week4-cloudtrail.tf` *(new)* | Added `aws_cloudtrail` trail writing to the central logs bucket. Without a trail, the EventBridge rule that fires on SG/NACL/route/flow-log changes would never receive events. |
| 2 | `week4-logging.tf` | Added two dynamic `statement` blocks to the logs S3 bucket policy: `s3:GetBucketAcl` for CloudTrail's AclCheck call, and `s3:PutObject` scoped to `AWSLogs/<account-id>/CloudTrail/*`. |
| 3 | `week4-monitoring.tf` | Replaced the invalid `sns:*` wildcard action in the SNS topic policy with the explicit set of allowed actions (`SNS:GetTopicAttributes`, `SNS:SetTopicAttributes`, `SNS:AddPermission`, `SNS:RemovePermission`, `SNS:DeleteTopic`, `SNS:Subscribe`, `SNS:ListSubscriptionsByTopic`, `SNS:Publish`). AWS rejects bare wildcards in SNS resource policies. |
| 4 | `variables.tf` | Consolidated four scattered variable declarations into the central file: `waf_blocked_ips` (was in `week3-waf.tf`), `enable_shield_advanced` and `enable_global_accelerator` (were in `week3-edge-dns.tf`), and the new `enable_cloudtrail` toggle. |
| 5 | `week3-waf.tf` | Removed duplicate `waf_blocked_ips` variable declaration (now in `variables.tf`). |
| 6 | `week3-edge-dns.tf` | Removed duplicate `enable_shield_advanced` / `enable_global_accelerator` declarations (now in `variables.tf`). |
| 7 | `terraform.tfvars.example` | Added `enable_cloudtrail = true` toggle so the new variable has an example value. |

## Verified deployment

All 17 connectivity and segmentation checks passed on a live deployment to `us-east-1`:

```
| 1  | app-a   | app-b        | HTTP 80 inside app tier         | PASS |
| 2  | app-a   | RDS          | MySQL 3306                      | PASS |
| 3  | app-a   | internet     | HTTPS via NAT                   | PASS |
| 4  | app-a   | internet     | HTTP 8080 out (no rule)         | PASS |
| 5  | app-a   | app-b        | SSH 22 (SSM only)               | PASS |
| 6  | app-a   | shared       | ICMP over TGW                   | PASS |
| 7  | app-a   | shared       | HTTP over TGW                   | PASS |
| 8  | shared  | app-a        | HTTP over TGW                   | PASS |
| 9  | app-a   | partner      | HTTP over peering               | PASS |
| 10 | partner | app-a        | HTTP over peering               | PASS |
| 11 | partner | shared       | Peering is not transitive       | PASS |
| 12 | partner | shared svc   | HTTP via PrivateLink            | PASS |
| 13 | on-prem | app-a        | ICMP over Site-to-Site VPN      | PASS |
| 14 | on-prem | app-a        | HTTP over Site-to-Site VPN      | PASS |
| 15 | on-prem | shared       | Blocked by TGW route table      | PASS |
| 16 | on-prem | RDS          | DB subnets have no TGW route    | PASS |
| 17 | shared  | on-prem      | Blocked by TGW route table      | PASS |
```

ALB and CloudFront endpoints both responded correctly from the public internet.
