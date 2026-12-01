# Namespace, ServiceAccount, secrets, StorageClass and the admin Service.

resource "kubernetes_namespace_v1" "this" {
  count = var.create_namespace ? 1 : 0
  metadata {
    name = var.namespace
  }
}

resource "kubernetes_service_account_v1" "arc" {
  metadata {
    name      = local.service_account
    namespace = local.namespace
    annotations = local.s3 && var.iam_mode == "irsa" ? {
      "eks.amazonaws.com/role-arn" = aws_iam_role.arc[0].arn
    } : {}
  }
}

# ---------------------------------------------------------------------------
# Secrets: given to the chart as existingSecret, so their values never appear
# in Helm values or the plan diff. They are still in Terraform state.
# ---------------------------------------------------------------------------

resource "random_password" "bootstrap_token" {
  length  = 48
  special = false
}

resource "random_password" "shared_secret" {
  length  = 64
  special = false
}

resource "kubernetes_secret_v1" "license" {
  count = var.license_secret_name == null ? 1 : 0
  metadata {
    name      = local.license_secret
    namespace = local.namespace
  }
  data = {
    "license-key" = var.license_key
  }
}

resource "kubernetes_secret_v1" "bootstrap_token" {
  metadata {
    name      = local.token_secret
    namespace = local.namespace
  }
  data = {
    "bootstrap-token" = random_password.bootstrap_token.result
  }
}

resource "kubernetes_secret_v1" "shared_secret" {
  metadata {
    name      = local.cluster_secret
    namespace = local.namespace
  }
  data = {
    "shared-secret" = random_password.shared_secret.result
  }
}

# ---------------------------------------------------------------------------
# StorageClass: EKS 1.30 and later has no default one. Encrypted gp3, created
# per release (StorageClasses are cluster-scoped), tagged so volumes left
# behind can be found.
# ---------------------------------------------------------------------------

resource "kubernetes_storage_class_v1" "gp3" {
  count = var.storage_class == null ? 1 : 0
  metadata {
    name = local.storage_class
  }
  storage_provisioner    = "ebs.csi.aws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  reclaim_policy         = local.reclaim_policy
  parameters = merge(
    {
      type      = "gp3"
      encrypted = "true"
    },
    { for i, k in keys(local.common_tags) : "tagSpecification_${i + 1}" => "${k}=${local.common_tags[k]}" },
  )
}

# ---------------------------------------------------------------------------
# Admin access: writer-0 only. The Terraform provider must talk to one node
# for a whole run, so it gets a Service that selects exactly one pod.
# ---------------------------------------------------------------------------

resource "kubernetes_service_v1" "admin" {
  count = var.admin_load_balancer == null ? 0 : 1
  metadata {
    name      = "${var.release_name}-admin"
    namespace = local.namespace
    annotations = merge(
      {
        "service.beta.kubernetes.io/aws-load-balancer-nlb-target-type" = "ip"
        "service.beta.kubernetes.io/aws-load-balancer-scheme"          = var.admin_load_balancer
        "service.beta.kubernetes.io/aws-load-balancer-additional-resource-tags" = join(",", [
          for k, v in local.common_tags : "${k}=${v}"
        ])
      },
      var.admin_certificate_arn == null ? {} : {
        "service.beta.kubernetes.io/aws-load-balancer-ssl-cert"               = var.admin_certificate_arn
        "service.beta.kubernetes.io/aws-load-balancer-ssl-ports"              = "443"
        "service.beta.kubernetes.io/aws-load-balancer-ssl-negotiation-policy" = "ELBSecurityPolicy-TLS13-1-2-2021-06"
      },
    )
  }
  spec {
    type = "LoadBalancer"
    # Set explicitly: the AWS Load Balancer Controller's webhook sets it on
    # every new LoadBalancer Service, and the field forces replacement, so
    # leaving it unset would replace the NLB on every apply.
    load_balancer_class         = "service.k8s.aws/nlb"
    load_balancer_source_ranges = var.admin_allowed_cidrs
    selector = {
      "statefulset.kubernetes.io/pod-name" = local.writer_pod_0
    }
    port {
      name        = var.admin_certificate_arn == null ? "http" : "https"
      port        = var.admin_certificate_arn == null ? 8000 : 443
      target_port = 8000
    }
  }
  depends_on = [helm_release.arc]
}
