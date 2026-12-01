# Plan-only tests with mocked providers: no AWS or Kubernetes needed.
#   terraform test

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { id = "us-east-2", name = "us-east-2", region = "us-east-2" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_eks_addon" {
    defaults = { addon_name = "eks-pod-identity-agent" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_resource "aws_iam_role" {
    override_during = plan
    defaults        = { arn = "arn:aws:iam::123456789012:role/arc-test" }
  }
  mock_resource "aws_s3_bucket" {
    override_during = plan
    defaults        = { id = "arc-test-bucket", arn = "arn:aws:s3:::arc-test-bucket" }
  }
}
mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {
  mock_resource "random_id" {
    override_during = plan
    defaults        = { hex = "abcd1234" }
  }
}

variables {
  cluster_name = "test"
  license_key  = "ARC-ENT-TEST"
  arc_version  = "27.01.1"
}

run "s3_mode_values" {
  command = plan

  variables {
    storage_mode  = "s3"
    release_name  = "metrics"
    namespace     = "data"
    bucket_prefix = "arc/prod"
  }

  assert {
    condition     = yamldecode(output.chart_values).storage.mode == "shared"
    error_message = "s3 mode must render storage.mode=shared"
  }
  assert {
    condition = alltrue([
      yamldecode(output.chart_values).storage.shared.external == true,
      yamldecode(output.chart_values).storage.shared.useSSL == true,
      yamldecode(output.chart_values).storage.shared.usePathStyle == false,
      yamldecode(output.chart_values).storage.shared.endpoint == "",
      yamldecode(output.chart_values).storage.shared.region == "us-east-2",
      yamldecode(output.chart_values).storage.shared.credentials.useIRSA == true,
    ])
    error_message = "s3 mode must point Arc at AWS S3 over HTTPS with virtual-hosted addressing and no static keys"
  }
  assert {
    condition     = yamldecode(output.chart_values).storage.shared.prefix == "arc/prod"
    error_message = "bucket_prefix must reach the chart"
  }
  assert {
    condition     = yamldecode(output.chart_values).fullnameOverride == "metrics"
    error_message = "pods must be named after the release"
  }
  assert {
    condition     = output.admin_pod == "metrics-writer-0" && output.admin_address == "metrics-writer-0.metrics-writer-headless.data.svc.cluster.local:8000"
    error_message = "admin pod and address must follow the release name and namespace"
  }
  assert {
    condition     = !strcontains(output.chart_values, "ARC-ENT-TEST")
    error_message = "the license key must not appear in Helm values"
  }
  assert {
    condition     = yamldecode(output.chart_values).license.existingSecret == "metrics-license"
    error_message = "the license must come from the module's Secret"
  }
  assert {
    condition     = yamldecode(output.chart_values).writer.persistence.size == "20Gi" && yamldecode(output.chart_values).compactor.persistence.size == "50Gi"
    error_message = "s3 mode volume defaults"
  }
  assert {
    condition     = yamldecode(output.chart_values).writer.persistence.storageClass == "data-metrics-gp3"
    error_message = "every role must use the module's StorageClass"
  }
}

run "local_mode_values" {
  command = plan

  variables {
    storage_mode = "local"
  }

  assert {
    condition     = yamldecode(output.chart_values).storage.mode == "local" && !can(yamldecode(output.chart_values).storage.shared)
    error_message = "local mode must not render shared storage settings"
  }
  assert {
    condition     = yamldecode(output.chart_values).compactor.persistence.size == "100Gi" && yamldecode(output.chart_values).writer.persistence.size == "100Gi"
    error_message = "local mode: the compactor holds a full replica, as big as a writer's"
  }
  assert {
    condition     = output.bucket_name == null && output.iam_role_arn == null
    error_message = "local mode creates no bucket and no role"
  }
}

run "governance_and_extra_env" {
  command = plan
  variables {
    storage_mode       = "s3"
    governance_enabled = true
    extra_env          = { ARC_LOG_LEVEL = "debug" }
  }
  assert {
    condition = alltrue([for role in ["writer", "reader", "compactor"] :
      contains(yamldecode(output.chart_values)[role].extraEnv, { name = "ARC_GOVERNANCE_ENABLED", value = "true" }) &&
      contains(yamldecode(output.chart_values)[role].extraEnv, { name = "ARC_LOG_LEVEL", value = "debug" })
    ])
    error_message = "governance_enabled and extra_env must reach every role"
  }
}

run "named_bucket_with_create_bucket" {
  command = plan
  variables {
    storage_mode = "s3"
    bucket_name  = "my-arc-bucket"
  }
  assert {
    condition     = yamldecode(output.chart_values).storage.shared.bucket == "arc-test-bucket"
    error_message = "a named bucket must plan (the bucket id comes from the mocked resource)"
  }
}

run "reclaim_policy_by_mode" {
  command = plan
  variables {
    storage_mode = "local"
  }
  assert {
    condition     = kubernetes_storage_class_v1.gp3[0].reclaim_policy == "Retain"
    error_message = "local mode must retain volumes: they hold the data"
  }
}

run "readers_zero_refused" {
  command = plan
  variables {
    storage_mode = "s3"
    readers      = 0
  }
  expect_failures = [var.readers]
}

run "kubernetes_tag_refused" {
  command = plan
  variables {
    storage_mode = "s3"
    tags         = { "kubernetes.io/x" = "y" }
  }
  expect_failures = [var.tags]
}

run "license_key_and_secret_refused" {
  command = plan
  variables {
    storage_mode        = "s3"
    license_secret_name = "mine"
  }
  expect_failures = [terraform_data.preconditions]
}

run "two_writers_refused" {
  command = plan
  variables {
    storage_mode = "s3"
    writers      = 2
  }
  expect_failures = [var.writers]
}

run "load_balancer_needs_cidrs" {
  command = plan
  variables {
    storage_mode        = "s3"
    admin_load_balancer = "internal"
  }
  expect_failures = [terraform_data.preconditions]
}

run "internet_facing_needs_certificate" {
  command = plan
  variables {
    storage_mode        = "s3"
    admin_load_balancer = "internet-facing"
    admin_allowed_cidrs = ["203.0.113.7/32"]
  }
  expect_failures = [terraform_data.preconditions]
}

run "license_required" {
  command = plan
  variables {
    storage_mode = "s3"
    license_key  = null
  }
  expect_failures = [terraform_data.preconditions]
}
