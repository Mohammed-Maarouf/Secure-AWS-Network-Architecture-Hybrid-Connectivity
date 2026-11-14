# Edge security, DDoS mitigation and Route 53 design (Week 3)

## Edge architecture

```mermaid
flowchart LR
  u((Users)) --> r53[Route 53]
  r53 --> cf[CloudFront<br/>TLS 1.2+, HTTP/3, security headers]
  cf --> waf1[WAF CLOUDFRONT scope]
  waf1 --> s3[(S3 private bucket<br/>OAC + SigV4)]
  u --> alb[ALB]
  alb --> waf2[WAF REGIONAL scope]
  waf2 --> app[EC2 app tier]
  shield[Shield Standard<br/>always on, L3/L4] -.-> cf & alb & r53
```

## WAF rule set (both web ACLs)

| Priority | Rule | Action | Purpose |
|----------|------|--------|---------|
| 0 | `block-listed-ips` (IP set) | Block | IR block list, from the `waf_blocked_ips` variable |
| 1 | `geo-block` | Block | Only when `waf_blocked_countries` is set |
| 2 | `rate-limit` | Block | More than `waf_rate_limit` requests per 5 minutes from one IP (HTTP flood) |
| 10 | AWSManagedRulesAmazonIpReputationList | Managed | Botnets, known scanners |
| 20 | AWSManagedRulesCommonRuleSet | Managed | OWASP Top 10 style: XSS, LFI, oversize bodies |
| 30 | AWSManagedRulesKnownBadInputsRuleSet | Managed | Log4j/JNDI, Java deserialisation, localhost Host headers |
| 40 | AWSManagedRulesSQLiRuleSet | Managed | SQL injection |

Logs go to CloudWatch (`aws-waf-logs-*`, with the Authorization header redacted). Metrics are on the CloudWatch dashboard, and the ALB rate-limit rule has an alarm.

**Testing:**

* `curl "https://<cf>/?id=1' OR '1'='1"` returns 403.
* `curl -H 'User-Agent: ${jndi:ldap://x}' http://<alb>/` returns 403.
* A burst such as `for i in $(seq 1 1000); do curl -s -o /dev/null http://<alb>/; done` starts returning 403 once the rate rule triggers, after 30-60 seconds.

## DDoS mitigation plan

| Layer | Threat | Control in this lab | Production addition |
|-------|--------|---------------------|---------------------|
| L3/L4 | SYN, UDP and reflection floods | Shield Standard on CloudFront, Route 53, ALB, and the EIPs. Only CloudFront and the ALB are internet-facing; everything else is private | Shield Advanced: 24/7 SRT, cost protection, health-based detection |
| L7 | HTTP floods, scrapers | WAF rate limit, IP reputation list, CloudFront caching absorbs repeated GETs | Bot Control, CAPTCHA/challenge actions, Shield Advanced automatic L7 mitigation |
| DNS | Query floods | Route 53 anycast, Shield Standard | — |
| Origin exposure | Attackers bypassing the CDN | S3 only accepts CloudFront (OAC). The ALB stays public in the lab for testing | Restrict the ALB SG to the CloudFront managed prefix list plus a secret origin header, or use CloudFront VPC origins |
| Capacity | Exhaustion | ALB scales automatically. The app tier is two instances | Auto Scaling group with target tracking on request count |

**Runbook during an attack:**

1. Confirm the attack from the dashboard (WAF blocked requests, ALB request count) and from the sampled requests in the WAF console.
2. Identify the top source IPs, countries and URIs from the WAF logs using CloudWatch Logs Insights:

   ```
   stats count(*) by httpRequest.clientIp | sort count desc | limit 20
   ```
3. Add the offending CIDRs to `waf_blocked_ips` or countries to `waf_blocked_countries`, then `terraform apply`. Lower `waf_rate_limit` if needed (minimum 100).
4. Increase CloudFront TTLs for hot objects so more requests are answered from the cache.
5. With Shield Advanced: engage the Shield Response Team through a support case.
6. Afterwards: review the logs, keep useful blocks as permanent rules, and document the event.

## Shield and Firewall Manager

* **Shield Standard** is automatic and free. Nothing to deploy.
* **Shield Advanced** costs USD 3,000/month with a 1-year commitment. Setting `enable_shield_advanced = true` adds protections for the ALB, CloudFront and the NAT EIP, but only after the subscription exists.
* **Firewall Manager** requires AWS Organizations and a delegated admin account. In a multi-account setup it would use:
  * a `WAFV2` policy that forces this same rule set onto every ALB and CloudFront distribution in the organisation, and auto-remediates resources without an ACL;
  * a `SHIELD_ADVANCED` policy for automatic protection of new resources;
  * a `SECURITY_GROUPS_CONTENT_AUDIT` policy that flags any SG allowing 0.0.0.0/0 on 22 or 3389;
  * a `NETWORK_FIREWALL` or `DNS_FIREWALL` policy for centrally managed egress filtering.

  It is not deployed here because a single lab account cannot be its own Firewall Manager administrator.

## Route 53 design

| Record (private zone `lab.internal`, shared by the app, shared and partner VPCs) | Type | Target |
|-----|------|--------|
| `app` | A alias | ALB, evaluate target health |
| `www` | CNAME failover | PRIMARY: ALB (HTTP health check on `/`); SECONDARY: CloudFront (HTTPS health check) |
| `db` | CNAME | RDS endpoint |
| `cdn` | CNAME | CloudFront domain |
| `svc` | CNAME | PrivateLink endpoint DNS (resolves from the partner VPC) |

**Failover test:** quarantine both app instances, or stop nginx through SSM. The ALB health check fails after about 90 seconds (3 × 30 seconds), and `dig www.lab.internal` from an instance then returns the CloudFront name.

A public hosted zone would need a registered domain. The design is the same, using alias records to CloudFront and an ACM certificate in us-east-1.

## CloudFront vs Global Accelerator

| | CloudFront | Global Accelerator |
|-|------------|--------------------|
| Layer | L7 (HTTP/HTTPS, WebSocket) | L4 (TCP/UDP) |
| Caching | Yes | No |
| Entry point | DNS name, IPs change | 2 static anycast IPs |
| WAF | Yes, directly attached | No (attach WAF to the ALB behind it) |
| Best for | Web content, APIs, static sites | Gaming, VoIP, non-HTTP protocols, IP allow-listing, fast regional failover |
| Failover | Origin groups | Endpoint health checks, traffic dials, failover in under a minute |
| Pricing | Per request and GB | USD 0.025/hour fixed plus a data-transfer premium |

Set `enable_global_accelerator = true` to deploy one in front of the ALB, with client IP preservation, and compare latency with `curl -w '%{time_connect} %{time_total}'` against the accelerator IPs and the ALB.
