output "vpc_id" {
  value = aws_vpc.this.id
}

output "cidr" {
  value = aws_vpc.this.cidr_block
}

output "subnet_ids" {
  description = "Map of AZ key to subnet ID."
  value       = { for k, s in aws_subnet.private : k => s.id }
}

output "route_table_id" {
  value = aws_route_table.private.id
}

output "workload_sg_id" {
  value = aws_security_group.workload.id
}

output "instance_id" {
  value = aws_instance.test.id
}

output "instance_private_ip" {
  value = aws_instance.test.private_ip
}
