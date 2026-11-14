# Week 4 - CloudWatch detection: metric filters on the app VPC flow logs,
# alarms, an EventBridge rule for network-control changes, and a dashboard.

resource "aws_sns_topic" "alerts" {
  name = "${local.name}-security-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count = var.alert_email == "" ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "aws_iam_policy_document" "alerts_topic" {
  statement {
    sid       = "AccountOwnerManage"
    actions   = [
      "SNS:GetTopicAttributes",
      "SNS:SetTopicAttributes",
      "SNS:AddPermission",
      "SNS:RemovePermission",
      "SNS:DeleteTopic",
      "SNS:Subscribe",
      "SNS:ListSubscriptionsByTopic",
      "SNS:Publish",
    ]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowEventBridgeAndCloudWatch"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts_topic.json
}

# ---------------------------------------------------------------------------
# Metric filters over the default flow log format:
# version account eni src dst srcport dstport protocol packets bytes start end action status
# ---------------------------------------------------------------------------

locals {
  metric_namespace = "${local.name}/Network"

  flow_metric_filters = {
    RejectedFlows = "[version, account, eni, source, destination, srcport, destport, protocol, packets, bytes, windowstart, windowend, action=\"REJECT\", flowlogstatus]"
    SshRdpProbes  = "[version, account, eni, source, destination, srcport, destport=22 || destport=3389, protocol, packets, bytes, windowstart, windowend, action, flowlogstatus]"
    DbPortFromNonApp = join("", [
      "[version, account, eni, source!=\"${join(".", slice(split(".", local.app_subnets["a"]), 0, 3))}.*\" && source!=\"${join(".", slice(split(".", local.app_subnets["b"]), 0, 3))}.*\", ",
      "destination, srcport, destport=${local.db_port}, protocol, packets, bytes, windowstart, windowend, action, flowlogstatus]",
    ])
  }
}

resource "aws_cloudwatch_log_metric_filter" "flow" {
  for_each = local.flow_metric_filters

  name           = "${local.name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.flow_app.name
  pattern        = each.value

  metric_transformation {
    name          = each.key
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
  }
}

# ---------------------------------------------------------------------------
# Alarms
# ---------------------------------------------------------------------------

locals {
  alarms = {
    rejected-flows-spike = {
      description = "Rejected flows in the app VPC above threshold: possible scan or blocked attack."
      namespace   = local.metric_namespace
      metric      = "RejectedFlows"
      stat        = "Sum"
      threshold   = var.rejected_flows_alarm_threshold
      operator    = "GreaterThanThreshold"
      dimensions  = {}
    }
    ssh-rdp-probes = {
      description = "SSH or RDP attempts inside the app VPC. Access is SSM-only, so any attempt is suspicious."
      namespace   = local.metric_namespace
      metric      = "SshRdpProbes"
      stat        = "Sum"
      threshold   = 10
      operator    = "GreaterThanThreshold"
      dimensions  = {}
    }
    db-access-from-non-app = {
      description = "Traffic to the database port from outside the app subnets."
      namespace   = local.metric_namespace
      metric      = "DbPortFromNonApp"
      stat        = "Sum"
      threshold   = 0
      operator    = "GreaterThanThreshold"
      dimensions  = {}
    }
    alb-5xx = {
      description = "ALB returning 5xx errors."
      namespace   = "AWS/ApplicationELB"
      metric      = "HTTPCode_ELB_5XX_Count"
      stat        = "Sum"
      threshold   = 10
      operator    = "GreaterThanThreshold"
      dimensions  = { LoadBalancer = aws_lb.app.arn_suffix }
    }
    alb-unhealthy-targets = {
      description = "At least one app instance is failing ALB health checks."
      namespace   = "AWS/ApplicationELB"
      metric      = "UnHealthyHostCount"
      stat        = "Maximum"
      threshold   = 0
      operator    = "GreaterThanThreshold"
      dimensions  = { LoadBalancer = aws_lb.app.arn_suffix, TargetGroup = aws_lb_target_group.app.arn_suffix }
    }
    waf-alb-rate-limit = {
      description = "The ALB web ACL rate-limit rule is blocking requests (possible HTTP flood)."
      namespace   = "AWS/WAFV2"
      metric      = "BlockedRequests"
      stat        = "Sum"
      threshold   = 100
      operator    = "GreaterThanThreshold"
      dimensions  = { WebACL = aws_wafv2_web_acl.regional.name, Region = var.region, Rule = "rate-limit" }
    }
  }

  vpn_alarm = local.enable_s2s_vpn ? {
    vpn-tunnels-down = {
      description = "Every Site-to-Site VPN tunnel is down."
      namespace   = "AWS/VPN"
      metric      = "TunnelState"
      stat        = "Maximum"
      threshold   = 1
      operator    = "LessThanThreshold"
      dimensions  = { VpnId = aws_vpn_connection.onprem[0].id }
    }
  } : {}
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = merge(local.alarms, local.vpn_alarm)

  alarm_name          = "${local.name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  statistic           = each.value.stat
  dimensions          = each.value.dimensions
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = each.value.operator
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# ---------------------------------------------------------------------------
# EventBridge: alert on any change to security groups, NACLs, routes, or
# flow logs. Needs CloudTrail management events (on by default in an
# account's event history; a trail is required for EventBridge delivery).
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "network_changes" {
  name        = "${local.name}-network-control-changes"
  description = "Security group, NACL, route table, and flow log changes"

  event_pattern = jsonencode({
    source      = ["aws.ec2"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource = ["ec2.amazonaws.com"]
      eventName = [
        "AuthorizeSecurityGroupIngress", "AuthorizeSecurityGroupEgress",
        "RevokeSecurityGroupIngress", "RevokeSecurityGroupEgress",
        "ModifyInstanceAttribute", "ModifyNetworkInterfaceAttribute",
        "CreateNetworkAclEntry", "ReplaceNetworkAclEntry", "DeleteNetworkAclEntry",
        "ReplaceNetworkAclAssociation",
        "CreateRoute", "ReplaceRoute", "DeleteRoute",
        "DeleteFlowLogs", "DeleteTrafficMirrorSession",
      ]
    }
  })
}

resource "aws_cloudwatch_event_target" "network_changes" {
  rule      = aws_cloudwatch_event_rule.network_changes.name
  target_id = "sns"
  arn       = aws_sns_topic.alerts.arn

  input_transformer {
    input_paths = {
      event = "$.detail.eventName"
      user  = "$.detail.userIdentity.arn"
      ip    = "$.detail.sourceIPAddress"
      time  = "$.time"
    }
    input_template = "\"[${local.name}] <event> by <user> from <ip> at <time>\""
  }
}

# ---------------------------------------------------------------------------
# Dashboard
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "network" {
  dashboard_name = "${local.name}-network-security"

  dashboard_body = jsonencode({
    widgets = concat([
      {
        type   = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title   = "App VPC flow detections"
          region  = var.region
          stat    = "Sum"
          period  = 300
          metrics = [for m in keys(local.flow_metric_filters) : [local.metric_namespace, m]]
        }
      },
      {
        type   = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title  = "ALB requests and errors"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", aws_lb.app.arn_suffix],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", aws_lb.app.arn_suffix],
            ["AWS/ApplicationELB", "HTTPCode_Target_4XX_Count", "LoadBalancer", aws_lb.app.arn_suffix],
          ]
        }
      },
      {
        type   = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title  = "WAF allowed vs blocked (ALB)"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/WAFV2", "AllowedRequests", "WebACL", aws_wafv2_web_acl.regional.name, "Region", var.region, "Rule", "ALL"],
            ["AWS/WAFV2", "BlockedRequests", "WebACL", aws_wafv2_web_acl.regional.name, "Region", var.region, "Rule", "ALL"],
          ]
        }
      },
      {
        type   = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title  = "NAT gateway traffic"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/NATGateway", "BytesOutToDestination", "NatGatewayId", aws_nat_gateway.app.id],
            ["AWS/NATGateway", "BytesInFromDestination", "NatGatewayId", aws_nat_gateway.app.id],
            ["AWS/NATGateway", "ConnectionAttemptCount", "NatGatewayId", aws_nat_gateway.app.id],
          ]
        }
      },
      ],
      local.enable_s2s_vpn ? [{
        type   = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title  = "Site-to-Site VPN"
          region = var.region
          period = 300
          metrics = [
            ["AWS/VPN", "TunnelState", "VpnId", aws_vpn_connection.onprem[0].id, { stat = "Maximum" }],
            ["AWS/VPN", "TunnelDataIn", "VpnId", aws_vpn_connection.onprem[0].id, { stat = "Sum" }],
            ["AWS/VPN", "TunnelDataOut", "VpnId", aws_vpn_connection.onprem[0].id, { stat = "Sum" }],
          ]
        }
      }] : []
    )
  })
}
