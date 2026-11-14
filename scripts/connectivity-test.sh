#!/usr/bin/env bash
# Runs the connectivity and segmentation test matrix over SSM Run Command and
# writes a Markdown report to results/connectivity-<timestamp>.md.
#
# Requirements: terraform (state in the parent folder), aws CLI v2, jq.
# Usage:        ./scripts/connectivity-test.sh
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p results

tf() { terraform output -json "$1"; }

REGION=$(terraform output -raw region)
APP_A_ID=$(tf app_instances | jq -r '.a.id')
APP_A_IP=$(tf app_instances | jq -r '.a.private_ip')
APP_B_IP=$(tf app_instances | jq -r '.b.private_ip')
SHARED_ID=$(tf spoke_instances | jq -r '.shared.id')
SHARED_IP=$(tf spoke_instances | jq -r '.shared.private_ip')
PARTNER_ID=$(tf spoke_instances | jq -r '.partner.id')
PARTNER_IP=$(tf spoke_instances | jq -r '.partner.private_ip')
RDS=$(terraform output -raw rds_endpoint)
ALB=$(terraform output -raw alb_url)
CF=$(terraform output -raw cloudfront_url)
PL_DNS=$(tf privatelink_endpoint_dns | jq -r '. // empty')
VPN=$(tf site_to_site_vpn)
ONPREM_ID=$(echo "$VPN" | jq -r '.strongswan_instance // empty')
ONPREM_IP=$(echo "$VPN" | jq -r '.strongswan_private_ip // empty')

REPORT="results/connectivity-$(date -u +%Y%m%dT%H%M%SZ).md"

# run <instance-id> <shell command>  -> prints "PASS"/"FAIL" based on exit code
run() {
  local id="$1" cmd="$2" cid status
  cid=$(aws ssm send-command --region "$REGION" --instance-ids "$id" \
    --document-name AWS-RunShellScript \
    --parameters "$(jq -nc --arg c "$cmd" '{commands: [$c]}')" \
    --query Command.CommandId --output text)
  for _ in $(seq 1 30); do
    sleep 2
    status=$(aws ssm get-command-invocation --region "$REGION" --command-id "$cid" \
      --instance-id "$id" --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in
      Success) echo "reachable"; return ;;
      Failed|TimedOut|Cancelled) echo "blocked"; return ;;
    esac
  done
  echo "no-result"
}

http() { echo "curl -s -o /dev/null -m 5 -w '%{http_code}' http://$1 | grep -q 200"; }
icmp() { echo "ping -c 2 -W 2 $1"; }
tcp()  { echo "timeout 5 bash -c 'echo > /dev/tcp/$1/$2'"; }

{
  echo "# Connectivity and segmentation test report"
  echo
  echo "Generated $(date -u '+%Y-%m-%d %H:%M UTC')"
  echo
  echo "| # | From | To | Test | Expected | Result | Verdict |"
  echo "|---|------|----|------|----------|--------|---------|"
} > "$REPORT"

n=0
check() {
  local from_name="$1" from_id="$2" to_name="$3" desc="$4" expected="$5" cmd="$6" result verdict
  n=$((n + 1))
  if [ -z "$from_id" ]; then
    echo "| $n | $from_name | $to_name | $desc | $expected | skipped | - |" >> "$REPORT"
    return
  fi
  result=$(run "$from_id" "$cmd")
  [ "$result" = "$expected" ] && verdict="PASS" || verdict="**FAIL**"
  printf '| %s | %s | %s | %s | %s | %s | %s |\n' "$n" "$from_name" "$to_name" "$desc" "$expected" "$result" "$verdict" | tee -a "$REPORT"
}

# Week 1 - tiers
check "app-a" "$APP_A_ID" "app-b"   "HTTP 80 inside app tier"  reachable "$(http "$APP_B_IP")"
check "app-a" "$APP_A_ID" "RDS"     "MySQL 3306"               reachable "$(tcp "$RDS" 3306)"
check "app-a" "$APP_A_ID" "internet" "HTTPS via NAT"           reachable "curl -s -o /dev/null -m 5 https://aws.amazon.com"
check "app-a" "$APP_A_ID" "internet" "HTTP 8080 out (no rule)" blocked   "$(tcp 1.1.1.1 8080)"
check "app-a" "$APP_A_ID" "app-b"   "SSH 22 (SSM only)"        blocked   "$(tcp "$APP_B_IP" 22)"

# Week 2 - peering, TGW, PrivateLink, VPN segmentation
check "app-a"   "$APP_A_ID"   "shared"  "ICMP over TGW"              reachable "$(icmp "$SHARED_IP")"
check "app-a"   "$APP_A_ID"   "shared"  "HTTP over TGW"              reachable "$(http "$SHARED_IP")"
check "shared"  "$SHARED_ID"  "app-a"   "HTTP over TGW"              reachable "$(http "$APP_A_IP")"
check "app-a"   "$APP_A_ID"   "partner" "HTTP over peering"          reachable "$(http "$PARTNER_IP")"
check "partner" "$PARTNER_ID" "app-a"   "HTTP over peering"          reachable "$(http "$APP_A_IP")"
check "partner" "$PARTNER_ID" "shared"  "Peering is not transitive"  blocked   "$(icmp "$SHARED_IP")"
if [ -n "$PL_DNS" ]; then
  check "partner" "$PARTNER_ID" "shared svc" "HTTP via PrivateLink"  reachable "$(http "$PL_DNS")"
fi
if [ -n "$ONPREM_ID" ]; then
  check "on-prem" "$ONPREM_ID" "app-a"  "ICMP over Site-to-Site VPN" reachable "$(icmp "$APP_A_IP")"
  check "on-prem" "$ONPREM_ID" "app-a"  "HTTP over Site-to-Site VPN" reachable "$(http "$APP_A_IP")"
  check "on-prem" "$ONPREM_ID" "shared" "Blocked by TGW route table" blocked   "$(icmp "$SHARED_IP")"
  check "on-prem" "$ONPREM_ID" "RDS"    "DB subnets have no TGW route" blocked "$(tcp "$RDS" 3306)"
  check "shared"  "$SHARED_ID" "on-prem" "Blocked by TGW route table" blocked  "$(icmp "$ONPREM_IP")"
fi

# Week 3 - edge (run from the machine executing this script)
n=$((n + 1))
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$CF/")
echo "| $n | this machine | CloudFront | GET / | 200 | $code | $([ "$code" = 200 ] && echo PASS || echo '**FAIL**') |" >> "$REPORT"
n=$((n + 1))
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$CF/?id=1%27%20OR%20%271%27=%271")
echo "| $n | this machine | CloudFront | SQLi probe blocked by WAF | 403 | $code | $([ "$code" = 403 ] && echo PASS || echo '**FAIL**') |" >> "$REPORT"
n=$((n + 1))
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$ALB/")
echo "| $n | this machine | ALB | GET / | 200 | $code | $([ "$code" = 200 ] && echo PASS || echo '**FAIL**') |" >> "$REPORT"
n=$((n + 1))
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -H 'User-Agent: ${jndi:ldap://x}' "$ALB/")
echo "| $n | this machine | ALB | Log4j probe blocked by WAF | 403 | $code | $([ "$code" = 403 ] && echo PASS || echo '**FAIL**') |" >> "$REPORT"
n=$((n + 1))
site_bucket=$(terraform output -raw site_bucket)
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$site_bucket.s3.amazonaws.com/index.html")
echo "| $n | this machine | S3 direct | Bucket is private (OAC only) | 403 | $code | $([ "$code" = 403 ] && echo PASS || echo '**FAIL**') |" >> "$REPORT"

echo
echo "Report written to $REPORT"
