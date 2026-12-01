data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  s3 = var.storage_mode == "s3"

  # Pod and resource names: fullnameOverride makes them <release>-writer-0.
  fullname        = var.release_name
  service_account = "${var.release_name}-arc"
  writer_pod_0    = "${var.release_name}-writer-0"
  writer_headless = "${var.release_name}-writer-headless"
  namespace       = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata[0].name : var.namespace

  license_secret = coalesce(var.license_secret_name, "${var.release_name}-license")
  token_secret   = "${var.release_name}-bootstrap-token"
  cluster_secret = "${var.release_name}-shared-secret"

  # StorageClasses are cluster-scoped: the name carries the namespace too.
  storage_class  = coalesce(var.storage_class, "${var.namespace}-${var.release_name}-gp3")
  reclaim_policy = coalesce(var.volume_reclaim_policy, local.s3 ? "Delete" : "Retain")
  bucket_region  = !local.s3 ? null : coalesce(var.bucket_region, try(data.aws_s3_bucket.existing[0].region, null), data.aws_region.current.region)

  writer_volume_size    = coalesce(var.writer_volume_size, local.s3 ? "20Gi" : "100Gi")
  compactor_volume_size = coalesce(var.compactor_volume_size, local.s3 ? "50Gi" : local.writer_volume_size)

  bucket_name = local.s3 ? (var.create_bucket ? aws_s3_bucket.this[0].id : var.bucket_name) : null

  common_tags = merge(var.tags, {
    "app.kubernetes.io/managed-by" = "terraform"
    "basekick.net/arc-release"     = "${var.namespace}.${var.release_name}"
  })

  # Scheduling per role: never two pods of a role on one node, and prefer
  # different zones (each writer's EBS volume is zonal).
  affinity = { for role in ["writer", "reader", "compactor"] : role => {
    podAntiAffinity = merge(
      {
        requiredDuringSchedulingIgnoredDuringExecution = [{
          topologyKey = "kubernetes.io/hostname"
          labelSelector = { matchLabels = {
            "app.kubernetes.io/instance"  = var.release_name
            "app.kubernetes.io/component" = role
          } }
        }]
      },
      var.spread_across_zones ? {
        preferredDuringSchedulingIgnoredDuringExecution = [{
          weight = 100
          podAffinityTerm = {
            topologyKey = "topology.kubernetes.io/zone"
            labelSelector = { matchLabels = {
              "app.kubernetes.io/instance"  = var.release_name
              "app.kubernetes.io/component" = role
            } }
          }
        }]
      } : {}
    )
  } }

  extra_env = [for k, v in merge(
    var.governance_enabled ? { ARC_GOVERNANCE_ENABLED = "true" } : {},
    var.extra_env,
  ) : { name = k, value = v }]

  role_values = { for role, cfg in {
    writer    = { replicas = var.writers, size = local.writer_volume_size }
    reader    = { replicas = var.readers, size = var.reader_volume_size }
    compactor = { replicas = 1, size = local.compactor_volume_size }
    } : role => merge(
    {
      replicas    = cfg.replicas
      persistence = { size = cfg.size, storageClass = local.storage_class }
      affinity    = local.affinity[role]
      extraEnv    = local.extra_env
    },
    try(var.resources[role], null) == null ? {} : { resources = var.resources[role] },
  ) }

  values = {
    fullnameOverride = local.fullname
    image = merge(
      { repository = var.arc_image },
      var.arc_version == null ? {} : { tag = var.arc_version },
    )
    serviceAccount = { create = false, name = local.service_account }
    # Rolls the pods when the IAM role changes, so they pick up new credentials.
    podAnnotations = local.s3 ? { "basekick.net/iam-role" = "${var.iam_mode}:${aws_iam_role.arc[0].arn}" } : {}
    license        = { existingSecret = local.license_secret }
    auth           = { bootstrapToken = { existingSecret = local.token_secret } }
    cluster = {
      name         = var.release_name
      sharedSecret = { existingSecret = local.cluster_secret }
    }
    storage = merge(
      { mode = local.s3 ? "shared" : "local" },
      local.s3 ? {
        shared = {
          backend     = "s3"
          multiWriter = var.multi_writer
          external    = true
          bucket      = local.bucket_name
          prefix      = var.bucket_prefix
          region      = local.bucket_region
          # AWS S3 itself: HTTPS and virtual-hosted addressing. The chart's
          # defaults (useSSL=false, path style) are for SeaweedFS and MinIO,
          # and would send DuckDB's query reads over plain HTTP.
          endpoint     = ""
          useSSL       = true
          usePathStyle = false
          credentials  = { useIRSA = true }
        }
      } : {},
      { local = { storageClass = local.storage_class } },
    )
    seaweedfs    = { enabled = false }
    writer       = local.role_values.writer
    reader       = local.role_values.reader
    compactor    = merge(local.role_values.compactor, { enabled = var.compactor_enabled })
    nodeSelector = var.node_selector
    tolerations  = var.tolerations
    telemetry    = { enabled = var.telemetry_enabled }
    service = {
      writer = { type = var.writer_service_type }
      reader = { type = var.reader_service_type }
    }
  }
}

# A warning, not an error: the agent can also run as a self-managed DaemonSet.
check "pod_identity_agent" {
  data "aws_eks_addon" "pod_identity" {
    cluster_name = var.cluster_name
    addon_name   = "eks-pod-identity-agent"
  }
  assert {
    condition     = !local.s3 || var.iam_mode != "pod_identity" || data.aws_eks_addon.pod_identity.addon_version != null
    error_message = "iam_mode = \"pod_identity\" needs the EKS Pod Identity agent on cluster ${var.cluster_name} (the eks-pod-identity-agent add-on was not found). Without it Arc's pods get no S3 credentials."
  }
}

resource "terraform_data" "preconditions" {
  lifecycle {
    precondition {
      condition     = var.license_key != null || var.license_secret_name != null
      error_message = "Set license_key, or license_secret_name for a Secret you manage."
    }
    precondition {
      condition     = !(var.license_key != null && var.license_secret_name != null)
      error_message = "Set license_key or license_secret_name, not both."
    }
    precondition {
      condition     = !local.s3 || var.create_bucket || var.bucket_name != null
      error_message = "With create_bucket = false, set bucket_name."
    }
    precondition {
      condition     = !local.s3 || var.iam_mode != "irsa" || var.oidc_provider_arn != null
      error_message = "iam_mode = \"irsa\" needs oidc_provider_arn."
    }
    precondition {
      condition     = var.admin_load_balancer == null || length(var.admin_allowed_cidrs) > 0
      error_message = "admin_load_balancer needs admin_allowed_cidrs: an empty list would open the admin API to every address."
    }
    precondition {
      condition     = var.admin_load_balancer != "internet-facing" || var.admin_certificate_arn != null
      error_message = "An internet-facing admin load balancer needs admin_certificate_arn: Arc's API carries the admin token, so it must not cross the internet unencrypted."
    }
  }
}

resource "helm_release" "arc" {
  name       = var.release_name
  namespace  = local.namespace
  chart      = var.chart_path != null ? var.chart_path : "arc-enterprise"
  repository = var.chart_path != null ? null : var.chart_repository
  version    = var.chart_path != null ? null : var.chart_version

  values = concat([yamlencode(local.values)], var.helm_values)

  timeout = var.helm_timeout
  wait    = true
  atomic  = false

  depends_on = [
    terraform_data.preconditions,
    kubernetes_service_account_v1.arc,
    kubernetes_secret_v1.license,
    kubernetes_secret_v1.bootstrap_token,
    kubernetes_secret_v1.shared_secret,
    kubernetes_storage_class_v1.gp3,
    time_sleep.pod_identity_propagation,
    aws_iam_role_policy.arc_s3,
  ]
}
