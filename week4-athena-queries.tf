# Week 4 - saved Athena queries (detection use cases over VPC Flow Logs).
# Open Athena, pick the "<prefix>-network-forensics" workgroup, then
# "Saved queries". Every query scans the current month's partitions only.

locals {
  flow_table = "${aws_glue_catalog_database.network.name}.${aws_glue_catalog_table.flow_logs.name}"

  this_month = "year = date_format(current_date, '%Y') AND month = date_format(current_date, '%m')"

  app_subnet_cidr_checks = join(" OR ", [for c in values(local.app_subnets) : "contains('${c}', try(CAST(srcaddr AS IPADDRESS)))"])

  athena_queries = {
    "01-rejected-top-sources" = {
      description = "Sources with the most rejected flows in the last 24 hours (scanning, misconfiguration, blocked attacks)."
      sql         = <<-SQL
        SELECT srcaddr, dstaddr, dstport, protocol, count(*) AS rejected_flows, sum(packets) AS packets
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND action = 'REJECT'
          AND log_status = 'OK'
          AND from_unixtime(start) > now() - interval '24' hour
        GROUP BY srcaddr, dstaddr, dstport, protocol
        ORDER BY rejected_flows DESC
        LIMIT 50;
      SQL
    }

    "02-port-scan-detection" = {
      description = "Sources touching more than 20 distinct ports or 10 distinct hosts in the last hour (horizontal or vertical scan)."
      sql         = <<-SQL
        SELECT srcaddr,
               count(DISTINCT dstport) AS distinct_ports,
               count(DISTINCT dstaddr) AS distinct_hosts,
               sum(CASE WHEN action = 'REJECT' THEN 1 ELSE 0 END) AS rejected,
               min(from_unixtime(start)) AS first_seen,
               max(from_unixtime("end")) AS last_seen
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
          AND from_unixtime(start) > now() - interval '1' hour
        GROUP BY srcaddr
        HAVING count(DISTINCT dstport) > 20 OR count(DISTINCT dstaddr) > 10
        ORDER BY distinct_ports DESC;
      SQL
    }

    "03-admin-port-probes" = {
      description = "Attempts to reach SSH, RDP, and database ports. SSH and RDP are never allowed in this design."
      sql         = <<-SQL
        SELECT from_unixtime(start) AS time, srcaddr, dstaddr, dstport, action, vpc_id, instance_id
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
          AND dstport IN (22, 23, 3389, 3306, 5432, 1433, 6379, 9200)
        ORDER BY start DESC
        LIMIT 200;
      SQL
    }

    "04-egress-top-talkers" = {
      description = "Largest outbound transfers to public addresses (possible data exfiltration)."
      sql         = <<-SQL
        SELECT srcaddr, instance_id, dstaddr, dstport,
               sum(bytes) / 1048576.0 AS megabytes, count(*) AS flows
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
          AND action = 'ACCEPT'
          AND flow_direction = 'egress'
          AND NOT (contains('10.0.0.0/8', try(CAST(dstaddr AS IPADDRESS)))
                OR contains('172.16.0.0/12', try(CAST(dstaddr AS IPADDRESS)))
                OR contains('192.168.0.0/16', try(CAST(dstaddr AS IPADDRESS))))
        GROUP BY srcaddr, instance_id, dstaddr, dstport
        ORDER BY megabytes DESC
        LIMIT 50;
      SQL
    }

    "05-database-access-outside-app-tier" = {
      description = "Any flow to the MySQL port that does not come from the app subnets (policy violation or lateral movement)."
      sql         = <<-SQL
        SELECT from_unixtime(start) AS time, srcaddr, dstaddr, action, interface_id
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
          AND dstport = ${local.db_port}
          AND flow_direction = 'ingress'
          AND NOT (${local.app_subnet_cidr_checks})
        ORDER BY start DESC;
      SQL
    }

    "06-instance-timeline" = {
      description = "Every flow for one instance, for an incident timeline. Replace REPLACE_WITH_INSTANCE_ID first."
      sql         = <<-SQL
        SELECT from_unixtime(start) AS time, flow_direction, srcaddr, srcport, dstaddr, dstport,
               protocol, action, packets, bytes, tcp_flags
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND instance_id = 'REPLACE_WITH_INSTANCE_ID'
        ORDER BY start;
      SQL
    }

    "07-segmentation-violations" = {
      description = "Accepted traffic between the shared VPC and on-prem, or the partner VPC and the shared VPC. Should always be empty."
      sql         = <<-SQL
        SELECT from_unixtime(start) AS time, srcaddr, dstaddr, dstport, action, vpc_id
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
          AND action = 'ACCEPT'
          AND (
               (contains('${var.shared_vpc_cidr}', try(CAST(srcaddr AS IPADDRESS))) AND contains('${var.onprem_cidr}', try(CAST(dstaddr AS IPADDRESS))))
            OR (contains('${var.onprem_cidr}', try(CAST(srcaddr AS IPADDRESS))) AND contains('${var.shared_vpc_cidr}', try(CAST(dstaddr AS IPADDRESS))))
            OR (contains('${var.partner_vpc_cidr}', try(CAST(srcaddr AS IPADDRESS))) AND contains('${var.shared_vpc_cidr}', try(CAST(dstaddr AS IPADDRESS))))
          )
        ORDER BY start DESC;
      SQL
    }

    "08-hourly-accept-reject" = {
      description = "Accepted and rejected flow counts per hour and VPC, for a baseline."
      sql         = <<-SQL
        SELECT date_trunc('hour', from_unixtime(start)) AS hour, vpc_id, action, count(*) AS flows, sum(bytes) AS bytes
        FROM ${local.flow_table}
        WHERE ${local.this_month}
          AND log_status = 'OK'
        GROUP BY 1, 2, 3
        ORDER BY 1 DESC, 2, 3;
      SQL
    }
  }
}

resource "aws_athena_named_query" "this" {
  for_each = local.athena_queries

  name        = "${local.name}-${each.key}"
  description = each.value.description
  workgroup   = aws_athena_workgroup.network.id
  database    = aws_glue_catalog_database.network.name
  query       = each.value.sql
}
