# S3 bucket and the IAM role Arc's pods use for it (storage_mode = "s3").

resource "random_id" "bucket" {
  count       = local.s3 && var.create_bucket && var.bucket_name == null ? 1 : 0
  byte_length = 4
}

resource "aws_s3_bucket" "this" {
  count         = local.s3 && var.create_bucket ? 1 : 0
  bucket        = var.bucket_name != null ? var.bucket_name : "${trimsuffix(substr(replace(lower("${var.cluster_name}-${var.release_name}"), "_", "-"), 0, 54), "-")}-${join("", random_id.bucket[*].hex)}"
  force_destroy = var.force_destroy_bucket
  tags          = local.common_tags
}

resource "aws_s3_bucket_public_access_block" "this" {
  count                   = local.s3 && var.create_bucket ? 1 : 0
  bucket                  = aws_s3_bucket.this[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  count  = local.s3 && var.create_bucket ? 1 : 0
  bucket = aws_s3_bucket.this[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  count  = local.s3 && var.create_bucket ? 1 : 0
  bucket = aws_s3_bucket.this[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.kms_key_arn == null ? "AES256" : "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = var.kms_key_arn != null
  }
}

# Arc rewrites files when it compacts them: versioning would keep every
# replaced file. Incomplete multipart uploads are cleaned up after a week.
resource "aws_s3_bucket_lifecycle_configuration" "this" {
  count  = local.s3 && var.create_bucket ? 1 : 0
  bucket = aws_s3_bucket.this[0].id
  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "tls_only" {
  count = local.s3 && var.create_bucket ? 1 : 0
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.this[0].arn,
      "${aws_s3_bucket.this[0].arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  count      = local.s3 && var.create_bucket ? 1 : 0
  bucket     = aws_s3_bucket.this[0].id
  policy     = data.aws_iam_policy_document.tls_only[0].json
  depends_on = [aws_s3_bucket_public_access_block.this]
}

data "aws_s3_bucket" "existing" {
  count  = local.s3 && !var.create_bucket && var.bucket_region == null ? 1 : 0
  bucket = var.bucket_name
}

# ---------------------------------------------------------------------------
# IAM role for the pods
# ---------------------------------------------------------------------------

locals {
  bucket_arn   = local.s3 ? "arn:${data.aws_partition.current.partition}:s3:::${local.bucket_name}" : null
  object_scope = !local.s3 ? null : (var.bucket_prefix == "" ? "${local.bucket_arn}/*" : "${local.bucket_arn}/${var.bucket_prefix}/*")
  oidc_host    = var.oidc_provider_arn == null ? null : element(split("oidc-provider/", var.oidc_provider_arn), 1)
}

data "aws_iam_policy_document" "assume" {
  count = local.s3 ? 1 : 0

  dynamic "statement" {
    for_each = var.iam_mode == "pod_identity" ? [1] : []
    content {
      effect  = "Allow"
      actions = ["sts:AssumeRole", "sts:TagSession"]
      principals {
        type        = "Service"
        identifiers = ["pods.eks.amazonaws.com"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.iam_mode == "irsa" ? [1] : []
    content {
      effect  = "Allow"
      actions = ["sts:AssumeRoleWithWebIdentity"]
      principals {
        type        = "Federated"
        identifiers = [var.oidc_provider_arn]
      }
      condition {
        test     = "StringEquals"
        variable = "${local.oidc_host}:sub"
        values   = ["system:serviceaccount:${var.namespace}:${local.service_account}"]
      }
      condition {
        test     = "StringEquals"
        variable = "${local.oidc_host}:aud"
        values   = ["sts.amazonaws.com"]
      }
    }
  }
}

resource "aws_iam_role" "arc" {
  count                = local.s3 ? 1 : 0
  name_prefix          = substr("arc-${var.release_name}-", 0, 32)
  assume_role_policy   = data.aws_iam_policy_document.assume[0].json
  max_session_duration = 3600
  tags                 = local.common_tags
}

data "aws_iam_policy_document" "s3" {
  count = local.s3 ? 1 : 0

  # HeadBucket at startup needs ListBucket on the bucket itself, without a
  # prefix condition.
  statement {
    sid       = "Bucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [local.bucket_arn]
  }

  statement {
    sid = "Objects"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ]
    resources = [local.object_scope]
  }

  dynamic "statement" {
    for_each = var.kms_key_arn == null ? [] : [1]
    content {
      sid       = "Kms"
      actions   = ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
      resources = [var.kms_key_arn]
    }
  }
}

resource "aws_iam_role_policy" "arc_s3" {
  count  = local.s3 ? 1 : 0
  name   = "arc-s3"
  role   = aws_iam_role.arc[0].id
  policy = data.aws_iam_policy_document.s3[0].json
}

resource "aws_eks_pod_identity_association" "arc" {
  count           = local.s3 && var.iam_mode == "pod_identity" ? 1 : 0
  cluster_name    = var.cluster_name
  namespace       = local.namespace
  service_account = local.service_account
  role_arn        = aws_iam_role.arc[0].arn
  tags            = local.common_tags
}

# Pod Identity associations are eventually consistent: a pod created inside
# the window gets no credentials until it is re-created.
resource "time_sleep" "pod_identity_propagation" {
  count           = local.s3 && var.iam_mode == "pod_identity" ? 1 : 0
  create_duration = "30s"
  depends_on      = [aws_eks_pod_identity_association.arc]
}
