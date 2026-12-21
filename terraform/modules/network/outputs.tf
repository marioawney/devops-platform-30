output "vpc_id" {
  description = "Id of the VPC."
  value       = aws_vpc.this.id
}

output "public_subnet_ids" {
  description = "Public subnets, in availability zone order."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private subnets, in availability zone order."
  value       = aws_subnet.private[*].id
}

output "app_security_group_id" {
  description = "Security group for the application instance."
  value       = aws_security_group.app.id
}

output "nat_gateway_id" {
  description = "NAT gateway id, or null when NAT is switched off."
  value       = var.enable_nat_gateway ? aws_nat_gateway.this[0].id : null
}

output "availability_zones" {
  description = "Availability zones the subnets were placed in."
  value       = aws_subnet.public[*].availability_zone
}
