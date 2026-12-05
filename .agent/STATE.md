# Project State (updated: 2026-12-05 11:10 +02:00)

## Goal
Four-week "Secure AWS Network Architecture & Hybrid Connectivity" lab in Terraform (`us-east-1`). Covers VPC core (ALB, EC2, RDS, SSM), hybrid networking (TGW, peering, PrivateLink, Site-to-Site & Client VPN), edge security (CloudFront, WAF, Route 53), and monitoring/IR (Flow Logs, Athena, Traffic Mirroring, CloudWatch, CloudTrail).

## Plan file
None (deliverables tracked in `README.md` and `HOW-TO-OPERATE.md`) | Current phase: Complete, published to GitHub, AWS lab destroyed

## Done
- Fixed scaffold (CloudTrail trail + S3 logs policy, explicit SNS topic actions, consolidated variables), verified 17/17 connectivity tests + ALB/CloudFront live, pushed to `github.com/omar-riadd/Secure-AWS-Network-Architecture` | `73f37e1`
- Destroyed all 284 AWS lab resources (`terraform destroy`, 2026-11-21); verified 0 resources in `terraform.tfstate` and clean scan across all 17 enabled AWS regions
- Generated `docs/project-documentation.docx` and `docs/manual-verification-guide.docx` (kept untracked)
- Verified `terraform validate`: passed (`Success! The configuration is valid.`)

## In progress
- None

## Next (in order)
1. Confirm old `dev-1` IAM access key is deactivated/deleted in AWS Console and old GitHub PAT is revoked.
2. Add screenshots to `docs/project-documentation.docx` if needed for submission; commit `docs/*.docx` if desired.
3. Optional: add an `enable_cloudfront` toggle for friends deploying on unverified new AWS accounts.

## Decisions made (and why)
- Added `week4-cloudtrail.tf` and logs bucket policy statements: required for EventBridge security-change alerts to fire.
- Replaced `sns:*` with explicit SNS actions in `week4-monitoring.tf`: AWS rejects bare wildcards in SNS topic policies.
- Consolidated `waf_blocked_ips`, `enable_shield_advanced`, `enable_global_accelerator`, and `enable_cloudtrail` into `variables.tf`.
- Gitignored `terraform.tfvars`, `*.tfstate*`, `tfplan*`, `*.ovpn`, `results/`, `evidence/` to prevent leaking secrets.
- Left `docs/*.docx` untracked per user request.

## Known issues / blockers / UNVERIFIED
- Lab infrastructure is intentionally destroyed (costs ~$15/day when running); live connectivity tests are UNVERIFIED post-destroy (last passed 17/17 on 2026-11-16).
- Layout of `docs/project-documentation.docx` and `docs/manual-verification-guide.docx` is UNVERIFIED in Word/LibreOffice.
- Unrelated pre-existing AWS resources remain in account `459338929194` (untouched): S3 bucket `security-lab-123` and log groups `/aws/lambda/serverless-get`, `/aws/lambda/serverless-writer`, `/ecs/lab4-webapp-task`.
- New AWS accounts hit default limits (8 vCPU EC2 quota, CloudFront account verification, NLB restriction).

## How to run / test
- Validate locally: `terraform validate`
- Deploy: `cp terraform.tfvars.example terraform.tfvars && terraform init && terraform apply` (15-20 min; wait ~5 min for SSM)
- Verify live: `./scripts/connectivity-test.sh`
- Destroy: `terraform apply -var='quarantined_app_instances=[]' && terraform destroy && terraform state list`

## Key files
- `variables.tf`, `locals.tf`, `outputs.tf`, `versions.tf`: shared config, CIDRs, outputs, providers
- `week1-*.tf` .. `week4-*.tf`: 4-week Terraform infrastructure
- `modules/spoke-vpc/`: reusable spoke VPC module
- `scripts/connectivity-test.sh`: automated 17-point SSM + edge test runner
- `README.md`, `HOW-TO-OPERATE.md`, `docs/edge-security.md`, `docs/ir-runbook.md`: architecture, ops, edge, and IR docs

## Git
- Branch: `main`
- Last commit: `73f37e1` Initial commit: Secure AWS Network Architecture 4-week lab
- Working tree: dirty (untracked `docs/manual-verification-guide.docx`, `docs/project-documentation.docx`, `.~lock.README.md#`)
