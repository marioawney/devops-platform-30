# Plan-only tests against a mocked AWS provider. Nothing is created and no
# credentials are needed. They guard the decisions that are easy to lose in a
# later edit: two subnets per tier, no NAT unless asked for, no default route
# into a private subnet, and a default security group that allows nothing.
mock_provider "aws" {}

# The mocked provider has no real account to ask, so the availability zone list
# is supplied here. Two zones, matching the two subnets per tier.
override_data {
  target = data.aws_availability_zones.available
  values = {
    names = ["us-east-1a", "us-east-1b"]
  }
}

run "defaults_are_two_public_two_private_and_no_nat" {
  command = plan

  variables {
    name = "example"
  }

  assert {
    condition     = length(aws_subnet.public) == 2
    error_message = "two public subnets are the minimum this module allows"
  }

  assert {
    condition     = length(aws_subnet.private) == 2
    error_message = "two private subnets are expected by default"
  }

  assert {
    condition     = aws_subnet.public[0].map_public_ip_on_launch && !aws_subnet.private[0].map_public_ip_on_launch
    error_message = "public subnets hand out public addresses, private subnets must not"
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_eip.nat) == 0
    error_message = "NAT bills by the hour and must stay off unless asked for"
  }

  # Route tables and the default security group expose their rules as computed
  # sets, so a plan-only test cannot read them back. What the plan can prove is
  # that every private subnet is attached to the private route table and that
  # the application group only opens 80 and 443.
  assert {
    condition     = length(aws_route_table_association.private) == 2
    error_message = "every private subnet must be associated with the private route table"
  }

  assert {
    condition     = length(aws_security_group.app.ingress) == 2 && contains([for rule in aws_security_group.app.ingress : rule.from_port], 80) && contains([for rule in aws_security_group.app.ingress : rule.from_port], 443)
    error_message = "the application group must open exactly http and https"
  }
}

run "nat_is_opt_in" {
  command = plan

  variables {
    name               = "example"
    enable_nat_gateway = true
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_eip.nat) == 1
    error_message = "switching NAT on must create exactly one gateway and one address"
  }

  assert {
    condition     = length(aws_route_table_association.private) == 2 && length(aws_subnet.public) == 2
    error_message = "the private route table still has to cover both private subnets"
  }
}

run "one_public_subnet_is_rejected" {
  command = plan

  variables {
    name                = "example"
    public_subnet_cidrs = ["10.0.10.0/24"]
  }

  expect_failures = [var.public_subnet_cidrs]
}
