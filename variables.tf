# ---------------------------------------------------------------------------
# General
# ---------------------------------------------------------------------------

variable "region" {
  description = "AWS region for the lab."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Short project name, used as a prefix for every resource."
  type        = string
  default     = "secnet"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,9}$", var.project))
    error_message = "project must be 2-10 characters: lowercase letters, digits, hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Environment name appended to the prefix."
  type        = string
  default     = "lab"

  validation {
    condition     = can(regex("^[a-z0-9]{1,6}$", var.environment))
    error_message = "environment must be 1-6 lowercase letters or digits."
  }
}

variable "force_destroy_buckets" {
  description = "Let terraform destroy delete non-empty S3 buckets. Keep true for a lab, false if the evidence must survive."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Week 1 - VPC core
# ---------------------------------------------------------------------------

variable "app_vpc_cidr" {
  description = "CIDR of the main application VPC (must be a /16)."
  type        = string
  default     = "10.0.0.0/16"
}

variable "instance_type" {
  description = "Instance type for every EC2 instance. Must be Nitro-based for Traffic Mirroring."
  type        = string
  default     = "t3.micro"
}

variable "alb_ingress_cidrs" {
  description = "Source CIDRs allowed to reach the public ALB on port 80."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t3.micro"
}

variable "db_engine_version" {
  description = "RDS MySQL engine version."
  type        = string
  default     = "8.4"
}

# ---------------------------------------------------------------------------
# Week 2 - connectivity and hybrid networking
# ---------------------------------------------------------------------------

variable "shared_vpc_cidr" {
  description = "CIDR of the shared-services spoke VPC (reached through the Transit Gateway)."
  type        = string
  default     = "10.1.0.0/16"
}

variable "partner_vpc_cidr" {
  description = "CIDR of the partner spoke VPC (reached through VPC peering and PrivateLink)."
  type        = string
  default     = "10.2.0.0/16"
}

variable "onprem_cidr" {
  description = "CIDR of the simulated on-premises network."
  type        = string
  default     = "192.168.0.0/16"
}

variable "client_vpn_cidr" {
  description = "Address pool handed to Client VPN users. /22 or larger, must not overlap any VPC."
  type        = string
  default     = "172.16.0.0/22"
}

variable "enable_transit_gateway" {
  description = "Create the Transit Gateway hub and its VPC attachments."
  type        = bool
  default     = true
}

variable "enable_site_to_site_vpn" {
  description = "Create the Site-to-Site VPN and the strongSwan on-prem simulator. Needs enable_transit_gateway."
  type        = bool
  default     = true
}

variable "enable_client_vpn" {
  description = "Create the Client VPN endpoint with mutual TLS authentication."
  type        = bool
  default     = true
}

variable "enable_privatelink" {
  description = "Create the PrivateLink endpoint service (shared VPC) and its consumer endpoint (partner VPC)."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Week 3 - edge security
# ---------------------------------------------------------------------------

variable "waf_rate_limit" {
  description = "Requests per 5 minutes from one IP before the WAF rate rule blocks it."
  type        = number
  default     = 500
}

variable "waf_blocked_countries" {
  description = "ISO 3166-1 alpha-2 country codes to geo-block. Empty disables the rule."
  type        = list(string)
  default     = []
}

variable "internal_domain" {
  description = "Name of the private Route 53 hosted zone."
  type        = string
  default     = "lab.internal"
}

# ---------------------------------------------------------------------------
# Week 4 - monitoring, detection, incident response
# ---------------------------------------------------------------------------

variable "enable_traffic_mirroring" {
  description = "Create the packet-capture sensor instance and mirror app instance traffic to it."
  type        = bool
  default     = true
}

variable "mirror_source" {
  description = "Which app instance (a or b) is the Traffic Mirroring source."
  type        = string
  default     = "a"

  validation {
    condition     = contains(["a", "b"], var.mirror_source)
    error_message = "mirror_source must be \"a\" or \"b\"."
  }
}

variable "log_retention_days" {
  description = "Retention for CloudWatch log groups and the flow log bucket."
  type        = number
  default     = 14
}

variable "rejected_flows_alarm_threshold" {
  description = "Rejected flow records per 5 minutes in the app VPC that trigger the alarm."
  type        = number
  default     = 500
}

variable "alert_email" {
  description = "Email address subscribed to the alerts SNS topic. Empty creates no subscription."
  type        = string
  default     = ""
}

variable "quarantined_app_instances" {
  description = "App instances (a and/or b) to isolate: quarantine security group, removed from the ALB, termination protection, EBS snapshot."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for k in var.quarantined_app_instances : contains(["a", "b"], k)])
    error_message = "quarantined_app_instances may only contain \"a\" and \"b\"."
  }
}

variable "ir_case_id" {
  description = "Incident case identifier stamped on quarantined instances and evidence snapshots."
  type        = string
  default     = "IR-0001"
}

# ---------------------------------------------------------------------------
# Week 3 - WAF (additional)
# ---------------------------------------------------------------------------

variable "waf_blocked_ips" {
  description = "IPv4 CIDRs to block at both web ACLs (incident response block list)."
  type        = list(string)
  default     = []
}

# ---------------------------------------------------------------------------
# Week 3 - optional costly features
# ---------------------------------------------------------------------------

variable "enable_shield_advanced" {
  description = "Create Shield Advanced protections. The account must ALREADY have a Shield Advanced subscription (USD 3,000/month)."
  type        = bool
  default     = false
}

variable "enable_global_accelerator" {
  description = "Put a Global Accelerator in front of the ALB for the CloudFront comparison (about USD 18/month)."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# Week 4 - CloudTrail
# ---------------------------------------------------------------------------

variable "enable_cloudtrail" {
  description = "Create a CloudTrail management-events trail. Required for the EventBridge security-change alert rule to fire."
  type        = bool
  default     = true
}
