variable "name" {
  description = "Prefix for every resource name and tag this module creates."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "One public subnet per entry, in availability zone order."
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) >= 2
    error_message = "Two public subnets are the minimum: one availability zone is not a network design."
  }
}

variable "private_subnet_cidrs" {
  description = "One private subnet per entry, in availability zone order."
  type        = list(string)
  default     = ["10.0.20.0/24", "10.0.21.0/24"]
}

variable "enable_nat_gateway" {
  description = "Give the private subnets a route to the internet through a NAT gateway. Off by default: it bills by the hour."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default = {
    project   = "devops-platform-30"
    managedby = "terraform"
  }
}
