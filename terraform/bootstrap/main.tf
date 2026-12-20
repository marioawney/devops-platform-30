provider "aws" {
  region = var.region

  default_tags {
    tags = var.tags
  }
}

# One bucket holds the state for every environment. The bootstrap module itself
# runs with local state, because the state bucket cannot hold its own state
# before it exists. That local file is the only state file that is not remote,
# and it is gitignored.

resource "aws_s3_bucket" "state" {
  bucket = var.bucket_name

  # Guarded rather than forbidden: destroying a state bucket is sometimes the
  # right thing in a sandbox account, and it should take a deliberate variable
  # rather than a typo.
  force_destroy = var.force_destroy
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }

    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# State files carry resource ids, addresses and sometimes secrets in plain
# text, so the bucket stays private and old versions expire on a schedule
# instead of accumulating forever.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}
