locals {
  replicas = local.prod ? { mirror = local.primary, recovery = local.recovery } : {}
  buckets  = merge({ media = local.primary }, local.replicas)
}

resource "aws_s3_bucket" "store" {
  for_each      = local.buckets
  region        = each.value
  bucket_prefix = "${local.name}-${each.key}-"
}

resource "aws_s3_bucket_public_access_block" "store" {
  for_each                = local.buckets
  region                  = each.value
  bucket                  = aws_s3_bucket.store[each.key].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "store" {
  for_each = local.buckets
  region   = each.value
  bucket   = aws_s3_bucket.store[each.key].id
  versioning_configuration { status = "Enabled" }
}

resource "aws_iam_role" "replication" {
  count = local.prod ? 1 : 0
  name  = "${local.name}-replication"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "s3.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "replication" {
  count = local.prod ? 1 : 0
  role  = aws_iam_role.replication[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetReplicationConfiguration", "s3:ListBucket"]
        Resource = aws_s3_bucket.store["media"].arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging"]
        Resource = "${aws_s3_bucket.store["media"].arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ReplicateObject", "s3:ReplicateTags"]
        Resource = [for name, region in local.replicas : "${aws_s3_bucket.store[name].arn}/*"]
      }
    ]
  })
}

resource "aws_s3_bucket_replication_configuration" "media" {
  count  = local.prod ? 1 : 0
  bucket = aws_s3_bucket.store["media"].id
  role   = aws_iam_role.replication[0].arn
  dynamic "rule" {
    for_each = local.replicas
    content {
      id       = rule.key
      priority = rule.key == "mirror" ? 1 : 2
      status   = "Enabled"
      filter {}
      delete_marker_replication { status = "Disabled" }
      destination {
        bucket        = aws_s3_bucket.store[rule.key].arn
        storage_class = "STANDARD"
      }
    }
  }
  depends_on = [aws_s3_bucket_versioning.store, aws_iam_role_policy.replication]
}
