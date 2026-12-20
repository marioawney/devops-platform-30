# Terraform's own test framework, run against a mocked AWS provider. Nothing is
# created and no credentials are needed: these tests read the plan and check the
# properties that matter for a state bucket.
mock_provider "aws" {}

run "state_bucket_is_locked_down" {
  command = plan

  variables {
    bucket_name = "example-devops-platform-30-tfstate"
  }

  assert {
    condition     = aws_s3_bucket.state.bucket == "example-devops-platform-30-tfstate"
    error_message = "the bucket name must come from the variable, not a literal"
  }

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "versioning must stay on, it is the only way back from a bad apply"
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.state.block_public_acls && aws_s3_bucket_public_access_block.state.block_public_policy && aws_s3_bucket_public_access_block.state.ignore_public_acls && aws_s3_bucket_public_access_block.state.restrict_public_buckets
    error_message = "all four public access blocks must stay on"
  }

  assert {
    condition     = contains([for rule in aws_s3_bucket_ownership_controls.state.rule : rule.object_ownership], "BucketOwnerEnforced")
    error_message = "object ownership must be enforced by the bucket owner"
  }

  assert {
    condition     = contains([for rule in aws_s3_bucket_server_side_encryption_configuration.state.rule : rule.apply_server_side_encryption_by_default[0].sse_algorithm], "AES256")
    error_message = "state must be encrypted at rest"
  }

  assert {
    condition     = aws_s3_bucket.state.force_destroy == false
    error_message = "force_destroy must default to false"
  }
}

run "backend_block_uses_s3_native_locking" {
  command = plan

  variables {
    bucket_name = "example-devops-platform-30-tfstate"
  }

  assert {
    condition     = strcontains(output.backend_block, "use_lockfile = true")
    error_message = "the backend block must use S3 native locking"
  }

  assert {
    condition     = !strcontains(output.backend_block, "dynamodb_table")
    error_message = "DynamoDB locking is deprecated, the backend block must not create a lock table"
  }

  assert {
    condition     = strcontains(output.backend_block, "encrypt      = true")
    error_message = "the backend must encrypt state"
  }
}
