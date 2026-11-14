# How to operate

This guide runs the lab from first deploy to teardown, week by week. All examples use the default name prefix `secnet-lab`; if you change `project` or `environment` in `terraform.tfvars`, the resource names change with them.

**Contents**

1. [Where to run it](#1-where-to-run-it)
2. [Get the code and set options](#2-get-the-code-and-set-options)
3. [Deploy](#3-deploy)
4. [Week 1: VPC core](#4-week-1-vpc-core)
5. [Week 2: hybrid connectivity](#5-week-2-hybrid-connectivity)
6. [Week 3: edge security](#6-week-3-edge-security)
7. [Week 4: detection and incident response](#7-week-4-detection-and-incident-response)
8. [Shut down](#8-shut-down)
9. [Troubleshooting](#9-troubleshooting)

## 1. Where to run it

The simplest place is **AWS CloudShell** (the terminal icon in the AWS console's top bar). It is already signed in to your account and has the AWS CLI, jq and the Session Manager plugin, so nothing is installed on your own computer.

Terraform is not preinstalled in CloudShell. Add it once (it stays in your CloudShell home folder):

```bash
mkdir -p ~/bin && cd ~/bin \
  && curl -sLo tf.zip https://releases.hashicorp.com/terraform/1.9.8/terraform_1.9.8_linux_amd64.zip \
  && unzip -o tf.zip && rm tf.zip && cd ~
terraform version
```

Set the console region (top right) to **us-east-1**, the default region of this project.

Any other Linux or macOS machine works too if it has Terraform 1.6+, AWS CLI v2, jq, bash and AWS credentials configured.

## 2. Get the code and set options

```bash
git clone https://github.com/omar-riadd/Secure-AWS-Network-Architecture.git
cd Secure-AWS-Network-Architecture
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` (for example with `nano terraform.tfvars`). At minimum, consider:

| Setting | What to put |
|---------|-------------|
| `alert_email` | Your email, to receive alarm notifications. AWS sends a confirmation link you must click. |
| `alb_ingress_cidrs` | `["<your IP>/32"]` to make the ALB reachable only from you. Default is open to everyone. |
| `enable_*` | Set Week 2 or Week 4 features to `false` to build one week at a time. |

## 3. Deploy

```bash
terraform init
terraform apply
```

Type `yes` when asked. The first apply takes about **15–20 minutes** (RDS, CloudFront and the Client VPN association are the slow parts).

After the apply finishes, **wait about 5 more minutes** so the instances finish installing software and register with Session Manager.

To build one week at a time, set these in `terraform.tfvars`, then turn them on and run `terraform apply` again as you reach each week:

```hcl
enable_transit_gateway   = false   # Week 2
enable_site_to_site_vpn  = false   # Week 2
enable_client_vpn        = false   # Week 2
enable_privatelink       = false   # Week 2
enable_traffic_mirroring = false   # Week 4
```

Show every URL, ID and resource name at any time:

```bash
terraform output
```

## 4. Week 1: VPC core

**Open the website through the ALB.** Reloading should alternate between app-a and app-b:

```bash
terraform output alb_url
```

**Get a shell on an instance.** There is no SSH and no bastion; access is Session Manager only:

```bash
aws ssm start-session --target $(terraform output -json app_instances | jq -r .a.id)
```

Console alternative: EC2 → select the instance → **Connect** → **Session Manager**.

**Test the database connection** from inside that session. It should print `open`:

```bash
timeout 3 bash -c 'echo > /dev/tcp/db.lab.internal/3306' && echo open
```

**Get the database password** (generated and stored by Secrets Manager):

```bash
aws secretsmanager get-secret-value \
  --secret-id $(terraform output -raw rds_master_secret_arn) \
  --query SecretString --output text
```

**Prove least privilege.** From an app instance session, SSH to the other app instance must fail:

```bash
timeout 3 bash -c 'echo > /dev/tcp/<app-b private IP>/22' && echo open || echo blocked
```

For the deliverables, the security group and NACL rule tables and the CIDR plan are in the [README](README.md).

## 5. Week 2: hybrid connectivity

**Run the full connectivity and segmentation test.** It tests every path (TGW, peering, PrivateLink, VPN, blocked paths, WAF, private S3) and writes a pass/fail table to `results/connectivity-<time>.md`, ready for the test report:

```bash
./scripts/connectivity-test.sh
```

**Check the Site-to-Site VPN tunnels.** Tunnel 1 should be `UP` a few minutes after deploy:

```bash
aws ec2 describe-vpn-connections \
  --query "VpnConnections[].VgwTelemetry[].[OutsideIpAddress,Status,StatusMessage]" \
  --output table
```

**Test VPN failover.** Open a session on the strongSwan instance (its ID is in `terraform output site_to_site_vpn`), then:

```bash
sudo ipsec status
sudo ipsec down aws-tunnel1
sudo ipsec up aws-tunnel2
sudo ipsec status
```

**Connect with Client VPN.** Save the profile, download it to your computer (CloudShell: **Actions** → **Download file**), and import it into the AWS VPN Client or OpenVPN Connect:

```bash
terraform output -raw client_vpn_config > lab.ovpn
```

Once connected, open `http://<app-a private IP>` in your browser. Access to on-prem is not authorized, by design.

**Use PrivateLink.** From a session on the **partner** instance, the shared service answers through the endpoint, although the partner VPC has no route to the shared VPC:

```bash
curl http://svc.lab.internal
```

**Document the routing.** Console → VPC → **Transit gateway route tables** shows the three segmented tables (`app`, `shared`, `onprem`). Console → VPC → **Route tables** shows the VPC-level routes.

## 6. Week 3: edge security

**Open the static site through CloudFront:**

```bash
terraform output cloudfront_url
```

**Check that WAF blocks attacks.** Both commands should print `403`:

```bash
# SQL injection at CloudFront
curl -s -o /dev/null -w '%{http_code}\n' "$(terraform output -raw cloudfront_url)/?id=1'%20OR%20'1'='1"

# Log4j probe at the ALB
curl -s -o /dev/null -w '%{http_code}\n' -H 'User-Agent: ${jndi:ldap://x}' "$(terraform output -raw alb_url)/"
```

**Check that the S3 bucket is private.** A direct request should return `403`:

```bash
curl -s -o /dev/null -w '%{http_code}\n' "https://$(terraform output -raw site_bucket).s3.amazonaws.com/index.html"
```

**Trigger the rate limit (HTTP flood simulation).** After about a minute, responses change from `200` to `403`:

```bash
ALB=$(terraform output -raw alb_url)
for i in $(seq 1 800); do curl -s -o /dev/null -w '%{http_code} ' "$ALB/"; done
```

**See what WAF blocked:** console → **WAF & Shield** → **Web ACLs** → `secnet-lab-alb-acl` → **Sampled requests**. Full logs are in CloudWatch Logs under `aws-waf-logs-secnet-lab-alb` and `aws-waf-logs-secnet-lab-cloudfront` (the CloudFront one is in us-east-1).

**Block an attacker IP.** Add it to `terraform.tfvars` and apply:

```hcl
waf_blocked_ips = ["1.2.3.4/32"]
```

```bash
terraform apply
```

**Test Route 53 failover.** In a session on **each** app instance, stop the web server:

```bash
sudo systemctl stop nginx
```

After about 2 minutes, run this from any instance. It should now answer with the CloudFront domain instead of the ALB:

```bash
dig +short www.lab.internal
```

Restore with `sudo systemctl start nginx` on both instances.

The DDoS mitigation plan, the WAF rule table and the CloudFront vs Global Accelerator comparison are in [docs/edge-security.md](docs/edge-security.md).

## 7. Week 4: detection and incident response

The full runbook with a case-log template is in [docs/ir-runbook.md](docs/ir-runbook.md). The short version:

**Step 1. Simulate the compromise.** The script is harmless: a port scan, SSH attempts, a blocked outbound connection, a marker file and a fake cron entry.

```bash
aws ssm send-command \
  --document-name secnet-lab-SimulateCompromise \
  --targets Key=tag:Name,Values=secnet-lab-app-a
```

**Step 2. Detect.** Wait about 10 minutes for the logs to arrive, then check:

- CloudWatch → **Alarms**: `secnet-lab-ssh-rdp-probes` and `secnet-lab-rejected-flows-spike` should be in alarm, and you receive an email.
- CloudWatch → **Dashboards** → `secnet-lab-network-security`.
- Athena → workgroup `secnet-lab-network-forensics` → **Saved queries**. Run `02-port-scan-detection` and `03-admin-port-probes`. Use `06-instance-timeline` with the instance ID to build the timeline.

**Step 3. Isolate the instance:**

```bash
terraform apply -var='quarantined_app_instances=["a"]' -var='ir_case_id=IR-0001'
```

This one change:

- replaces the instance's security group with the quarantine group (no inbound; outbound only to Session Manager and S3);
- removes it from the ALB;
- turns on termination protection;
- tags it `SecurityStatus=quarantined`;
- snapshots its disk as evidence.

**Step 4. Collect evidence.** Session Manager still works through the quarantine:

```bash
aws ssm send-command \
  --document-name secnet-lab-CollectEvidence \
  --targets Key=tag:Name,Values=secnet-lab-app-a \
  --parameters CaseId=IR-0001

aws s3 ls s3://$(terraform output -raw evidence_bucket)/evidence/IR-0001/ --recursive
```

**Step 5. Save the packet captures.** Open a session on the mirror sensor (ID from `terraform output mirror_sensor_instance`) and upload the pcaps. Replace `EVIDENCE_BUCKET` with the value of `terraform output evidence_bucket`:

```bash
sudo aws s3 cp /var/capture/ s3://EVIDENCE_BUCKET/evidence/IR-0001/pcaps/ --recursive
```

**Step 6. Recover.** Copy the evidence snapshot first if you want to keep it (`aws ec2 copy-snapshot`), because releasing the quarantine deletes it. Then replace the compromised instance with a clean one:

```bash
terraform apply -var='quarantined_app_instances=[]' -replace='aws_instance.app["a"]'
```

## 8. Shut down

The lab costs about **USD 15 per day** while it is running. Destroy it at the end of every session:

```bash
terraform apply -var='quarantined_app_instances=[]'   # only if something is quarantined
terraform destroy
```

Type `yes` when asked. Destroy takes about 10–15 minutes.

## 9. Troubleshooting

| Problem | Fix |
|---------|-----|
| Instance not listed in Session Manager | Wait 5–10 minutes after deploy. |
| ALB returns 502 or 503 | nginx is still installing; wait a few minutes and retry. |
| VPN tunnel stays `DOWN` | In a session on the strongSwan instance run `sudo ipsec statusall` and `sudo journalctl -u strongswan-starter -n 100`. |
| Athena returns no rows | Flow logs take about 10 minutes to reach S3; also check the query's month filter. |
| No alarm email | Confirm the SNS subscription from the email AWS sent. |
| `terraform destroy` fails on an EC2 instance | Something is still quarantined (termination protection). Run the first command of step 8. |
| `terraform apply` fails with an error | Read the resource name and message in the error. Most first-run errors are a single argument value; fix it in the named `.tf` file and run `apply` again. |
