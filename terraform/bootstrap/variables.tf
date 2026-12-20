variable "region" {
  description = "AWS region the state bucket lives in. Keep it the same region as the workloads that use it."
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique name for the Terraform state bucket, for example devops-platform-30-tfstate-<account id>."
  type        = string
}

variable "force_destroy" {
  description = "Allow `terraform destroy` to remove the bucket even when it still holds state versions. Leave false except in a throwaway account."
  type        = bool
  default     = false
}

variable "noncurrent_version_days" {
  description = "How long to keep old state versions. A bad apply is usually noticed within days, and old versions are the way back."
  type        = number
  default     = 90
}

variable "tags" {
  description = "Tags applied to every resource this module creates."
  type        = map(string)
  default = {
    project   = "devops-platform-30"
    managedby = "terraform"
  }
}
