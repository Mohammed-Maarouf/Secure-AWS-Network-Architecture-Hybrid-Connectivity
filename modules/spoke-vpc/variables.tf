variable "name" {
  description = "Name prefix for the spoke's resources."
  type        = string
}

variable "cidr" {
  description = "VPC CIDR (a /16)."
  type        = string
}

variable "azs" {
  description = "Map of AZ key (a, b) to availability zone name."
  type        = map(string)
}

variable "region" {
  description = "Region, used to build endpoint service names."
  type        = string
}

variable "ami" {
  description = "AMI for the test instance (Amazon Linux 2023)."
  type        = string
}

variable "instance_type" {
  description = "Instance type for the test instance."
  type        = string
}

variable "instance_profile" {
  description = "IAM instance profile with AmazonSSMManagedInstanceCore."
  type        = string
}

variable "internal_cidrs" {
  description = "CIDRs allowed to reach the workload on HTTP and ICMP."
  type        = list(string)
}
