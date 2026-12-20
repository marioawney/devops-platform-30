output "bucket" {
  description = "Name of the state bucket."
  value       = var.bucket_name
}

output "region" {
  description = "Region of the state bucket."
  value       = var.region
}

output "backend_block" {
  description = "The backend block to paste into terraform/backend.tf. Locking is S3 native, so there is no DynamoDB table."
  value       = <<-EOT
    terraform {
      backend "s3" {
        bucket       = "${var.bucket_name}"
        key          = "devops-platform-30/terraform.tfstate"
        region       = "${var.region}"
        encrypt      = true
        use_lockfile = true
      }
    }
  EOT
}
