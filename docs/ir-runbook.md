# Compromised EC2 instance: incident response runbook

The examples use the default prefix `secnet-lab` and instance `app-a`; adjust both to your deployment. Record every action with a UTC timestamp in the case log (template at the end).

## 0. Simulate the compromise (lab only)

```bash
aws ssm send-command \
  --document-name secnet-lab-SimulateCompromise \
  --targets Key=tag:Name,Values=secnet-lab-app-a \
  --comment "IR lab simulation"
```

The document generates only benign indicators:

* a port scan of the other app instance, a DB-subnet address and both spoke instances;
* 20 SSH connection attempts;
* an outbound attempt to 198.51.100.10:4444, a TEST-NET address that the security group blocks;
* the marker file `/tmp/.lab-implant` and the cron entry `/etc/cron.d/lab-ioc`.

## 1. Detect

| Signal | Where |
|--------|-------|
| `secnet-lab-ssh-rdp-probes` / `rejected-flows-spike` alarm | SNS email, CloudWatch Alarms |
| Scan pattern | Athena saved query `02-port-scan-detection` |
| SSH and DB probes | Athena `03-admin-port-probes` |
| Packet-level view | pcaps on the mirror sensor in `/var/capture` |

Note: CloudWatch flow log delivery takes 1-10 minutes, and S3/Athena delivery about 10 minutes.

## 2. Triage

1. Identify the instance: the `instance_id` column in the Athena results, or the ENI in the CloudWatch flow log.
2. Build a timeline with Athena query `06-instance-timeline` (replace the instance ID).
3. Check for egress to public addresses with `04-egress-top-talkers`. A hit is possible exfiltration and raises severity.
4. Decide on containment. Default for this lab: **contain, do not terminate**, because memory and disk are evidence.

## 3. Contain (isolate)

```bash
terraform apply \
  -var='quarantined_app_instances=["a"]' \
  -var='ir_case_id=IR-0001'
```

This applies, in one change:

| Action | Why |
|--------|-----|
| Security group swapped to `quarantine-sg` (no inbound; outbound 443 only to the SSM endpoints and S3) | Cuts attacker access and lateral movement, but keeps a forensic channel |
| Removed from the ALB target group | Stops serving users |
| Termination protection on | Prevents accidental or attacker-driven loss of evidence |
| Tags `SecurityStatus=quarantined`, `CaseId=IR-0001` | Tells other responders and automation |
| EBS snapshot of the root volume, tagged with the case | Preserves the disk at the moment of containment |

Traffic Mirroring stays on the ENI, so packet capture continues.

**Caveat on connection tracking:** changing a security group does not drop connections that are already tracked. If an active attacker session must be cut immediately, also add DENY entries to the subnet NACL for the attacker's IP. NACLs are stateless and apply at once. Remove them after the instance is moved or the session ends.

**Without Terraform** (manual equivalent):

```bash
aws ec2 modify-instance-attribute --instance-id i-xxxx --groups sg-quarantine
aws ec2 modify-instance-attribute --instance-id i-xxxx --disable-api-termination
aws elbv2 deregister-targets --target-group-arn <tg-arn> --targets Id=i-xxxx
aws ec2 create-snapshot --volume-id vol-xxxx --description "IR-0001 evidence" \
  --tag-specifications 'ResourceType=snapshot,Tags=[{Key=CaseId,Value=IR-0001}]'
```

Also detach or block the instance role's credentials if they may be stolen: attach an inline deny-all policy with a condition on `aws:TokenIssueTime` earlier than now. This is the AWS "revoke active sessions" pattern.

## 4. Collect evidence

Order of volatility: memory → network state → processes → disk.

1. **Volatile and system data**, through SSM. This works through the quarantine SG:

   ```bash
   aws ssm send-command \
     --document-name secnet-lab-CollectEvidence \
     --targets Key=tag:Name,Values=secnet-lab-app-a \
     --parameters CaseId=IR-0001
   ```

   The archive contains processes, sockets, routes, ARP, logins, users, cron, systemd units, files in temp folders with SHA-256 hashes, files modified in the last 24 hours, 48 hours of journal, kernel modules, the instance identity document, and `MANIFEST.sha256`. It is uploaded to `s3://<evidence-bucket>/evidence/IR-0001/<instance-id>/` together with a hash of the archive. The instance role can only `PutObject` there; it cannot read, overwrite with a new version, or delete earlier evidence.
2. **Memory (optional):** load LiME or AVML through Session Manager and upload the image the same way. Do this before any reboot.
3. **Disk:** the snapshot was taken at containment. For analysis, create a volume from it and attach it read-only to a separate forensic instance in an isolated subnet. Never mount it on the suspect host.
4. **Network:** copy the pcaps from the sensor to the evidence bucket, and export the Athena timeline query result (CSV in the workgroup's result location).
5. **Control plane:** pull the CloudTrail events for the instance and its role (`aws cloudtrail lookup-events --lookup-attributes AttributeKey=ResourceName,AttributeValue=i-xxxx`).

Hash everything on arrival and record the hashes in the case log. Set `force_destroy_buckets = false` before a real case: the evidence bucket then uses S3 Object Lock (governance mode, 30 days), and `terraform destroy` will not delete it.

## 5. Eradicate and recover

1. Do not clean the compromised host. Replace it: run `terraform apply -replace='aws_instance.app["a"]'` after the investigation is complete and evidence is secured.
2. Remove the root cause (patch, rotate secrets in Secrets Manager, tighten SG or IAM).
3. Bring the new instance back: `terraform apply -var='quarantined_app_instances=[]'`. Remember that the snapshot resource is removed with it, so copy the snapshot first if it must be kept: `aws ec2 copy-snapshot`.
4. Watch the alarms and the Athena queries for 24-48 hours for recurrence.

## 6. Lessons learned

Fill in after closing: detection time, containment time, what alerted first, gaps, and changes to SGs, NACLs, WAF or alarms.

## Case log template

| UTC time | Who | Action | Result / artifact | SHA-256 |
|----------|-----|--------|-------------------|---------|
| | | Alarm received | | |
| | | Quarantine applied | snapshot snap-... | |
| | | CollectEvidence run | s3://.../ir-....tar.gz | |
| | | pcaps copied | s3://... | |
| | | Instance replaced | | |
