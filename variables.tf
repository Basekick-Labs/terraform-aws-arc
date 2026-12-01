# ---------------------------------------------------------------------------
# Required
# ---------------------------------------------------------------------------

variable "cluster_name" {
  description = "Name of the existing EKS cluster to deploy Arc into."
  type        = string
}

variable "storage_mode" {
  description = "\"s3\": every node reads and writes one S3 bucket (shared object storage). \"local\": each node keeps Parquet on its own EBS volume and replicates peer to peer (local storage with peer replication)."
  type        = string

  validation {
    condition     = contains(["s3", "local"], var.storage_mode)
    error_message = "storage_mode must be \"s3\" or \"local\"."
  }
}

variable "license_key" {
  description = "Arc Enterprise license key (ARC-ENT-...). Stored in a Kubernetes Secret, never in Helm values. Leave null and set license_secret_name to use a Secret you manage."
  type        = string
  default     = null
  sensitive   = true
}

variable "license_secret_name" {
  description = "Name of an existing Secret in the namespace with the key \"license-key\". Used instead of license_key."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------
# Release
# ---------------------------------------------------------------------------

variable "namespace" {
  description = "Kubernetes namespace for Arc."
  type        = string
  default     = "arc"
}

variable "create_namespace" {
  description = "Create the namespace. Set false to deploy into one that exists."
  type        = bool
  default     = true
}

variable "release_name" {
  description = "Helm release name. Pods are named <release_name>-writer-0 and so on."
  type        = string
  default     = "arc"

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,30}[a-z0-9])?$", var.release_name))
    error_message = "release_name must be a DNS label of at most 32 characters: lowercase letters, digits and '-'."
  }
}

variable "chart_repository" {
  description = "Helm repository holding the arc-enterprise chart. OCI by default."
  type        = string
  default     = "oci://ghcr.io/basekick-labs/charts"
}

variable "chart_version" {
  description = "arc-enterprise chart version."
  type        = string
  default     = "0.6.0"
}

variable "chart_path" {
  description = "Local path to an arc-enterprise chart directory. Overrides chart_repository and chart_version; meant for testing unreleased charts."
  type        = string
  default     = null
}

variable "arc_image" {
  description = "Container image repository for Arc."
  type        = string
  default     = "ghcr.io/basekick-labs/arc"
}

variable "arc_version" {
  description = "Arc image tag. Null uses the chart's appVersion. Arc 27.01.1 or later is required."
  type        = string
  default     = null
}

variable "helm_timeout" {
  description = "Seconds Helm waits for every pod to become ready."
  type        = number
  default     = 1200
}

variable "helm_values" {
  description = "Extra values YAML documents for the chart, merged after the module's own. An escape hatch; keys the module sets for storage, secrets and identity should not be overridden."
  type        = list(string)
  default     = []
}

variable "telemetry_enabled" {
  description = "Let Arc send anonymous usage telemetry."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags for the AWS resources the module creates (bucket, IAM role, EBS volumes, load balancer)."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Topology
# ---------------------------------------------------------------------------

variable "writers" {
  description = "Writer pods. 3 or more for high availability; 1 for development. 2 is refused: it leaves no quorum after one loss."
  type        = number
  default     = 3

  validation {
    condition     = var.writers == 1 || var.writers >= 3
    error_message = "writers must be 1 (development) or 3 or more (2 has no failure tolerance)."
  }
}

variable "readers" {
  description = "Reader pods, for query throughput."
  type        = number
  default     = 2

  validation {
    condition     = var.readers >= 0
    error_message = "readers must be 0 or more."
  }
}

variable "compactor_enabled" {
  description = "Run the compactor (one pod)."
  type        = bool
  default     = true
}

variable "resources" {
  description = "Per-role Kubernetes resources, as {writer = {requests = {...}, limits = {...}}, reader = ..., compactor = ...}. Null keeps the chart defaults."
  type        = any
  default     = null
}

variable "node_selector" {
  description = "Node selector for every Arc pod."
  type        = map(string)
  default     = {}
}

variable "tolerations" {
  description = "Tolerations for every Arc pod."
  type        = list(any)
  default     = []
}

variable "spread_across_zones" {
  description = "Prefer placing pods of a role in different availability zones (and require different nodes). Turn off only for single-zone development clusters."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Storage: volumes (both modes: writers always have a WAL volume)
# ---------------------------------------------------------------------------

variable "storage_class" {
  description = "StorageClass for Arc's volumes. Null creates an encrypted gp3 class named <release_name>-gp3 (needs the EBS CSI driver add-on)."
  type        = string
  default     = null
}

variable "writer_volume_size" {
  description = "Writer volume. s3 mode: the WAL only. local mode: WAL and all Parquet. Cannot be changed after install by editing this value; expand the PVCs instead."
  type        = string
  default     = null
}

variable "reader_volume_size" {
  description = "Reader volume (local mode only: a full replica of the data)."
  type        = string
  default     = "100Gi"
}

variable "compactor_volume_size" {
  description = "Compactor volume. s3 mode: scratch space. local mode: a full replica. Null picks 50Gi for s3 and the writer size for local."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------
# Storage: S3 (storage_mode = "s3")
# ---------------------------------------------------------------------------

variable "create_bucket" {
  description = "Create the S3 bucket. Set false and give bucket_name to use one you have."
  type        = bool
  default     = true
}

variable "bucket_name" {
  description = "S3 bucket name. Null with create_bucket = true generates one."
  type        = string
  default     = null
}

variable "bucket_prefix" {
  description = "Key prefix for Arc's data inside the bucket. Empty for the bucket root."
  type        = string
  default     = ""

  validation {
    condition     = var.bucket_prefix == "" || can(regex("^[A-Za-z0-9!_.*'()-]+(/[A-Za-z0-9!_.*'()-]+)*$", var.bucket_prefix))
    error_message = "bucket_prefix must be a relative key prefix without leading or trailing '/'."
  }
}

variable "force_destroy_bucket" {
  description = "Let terraform destroy delete a bucket that still holds data."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "KMS key for bucket encryption. Null uses SSE-S3."
  type        = string
  default     = null
}

variable "multi_writer" {
  description = "s3 mode: every writer takes writes. Needs the shared_storage_multi_writer license feature; without it Arc exits at startup. false: one primary writer, the others are standbys."
  type        = bool
  default     = true
}

variable "iam_mode" {
  description = "How Arc's pods get AWS credentials for S3: \"pod_identity\" (EKS Pod Identity; needs the eks-pod-identity-agent add-on) or \"irsa\" (needs oidc_provider_arn)."
  type        = string
  default     = "pod_identity"

  validation {
    condition     = contains(["pod_identity", "irsa"], var.iam_mode)
    error_message = "iam_mode must be \"pod_identity\" or \"irsa\"."
  }
}

variable "oidc_provider_arn" {
  description = "The cluster's IAM OIDC provider ARN, for iam_mode = \"irsa\"."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------
# Access
# ---------------------------------------------------------------------------

variable "admin_load_balancer" {
  description = "Expose writer-0, the admin node for the Terraform provider and operators, through an NLB: null (none; use kubectl port-forward), \"internal\" or \"internet-facing\". Needs the AWS Load Balancer Controller."
  type        = string
  default     = null

  validation {
    condition     = var.admin_load_balancer == null || contains(["internal", "internet-facing"], coalesce(var.admin_load_balancer, "x"))
    error_message = "admin_load_balancer must be null, \"internal\" or \"internet-facing\"."
  }
}

variable "admin_allowed_cidrs" {
  description = "Source CIDRs allowed to reach the admin load balancer. Required when admin_load_balancer is set: an empty list would allow everyone."
  type        = list(string)
  default     = []
}

variable "admin_certificate_arn" {
  description = "ACM certificate for the admin load balancer's TLS listener. Required for \"internet-facing\" (Arc's API carries the admin token)."
  type        = string
  default     = null
}

variable "writer_service_type" {
  description = "Kubernetes Service type for the writer (ingest) Service."
  type        = string
  default     = "ClusterIP"
}

variable "reader_service_type" {
  description = "Kubernetes Service type for the reader (query) Service."
  type        = string
  default     = "ClusterIP"
}

variable "governance_enabled" {
  description = "Turn on query governance (per-token query limits; needs the query_governance license feature)."
  type        = bool
  default     = false
}

variable "extra_env" {
  description = "Extra environment variables for every Arc pod, as a map of name to value (for example ARC_LOG_LEVEL). Settings the module manages should not be overridden."
  type        = map(string)
  default     = {}
}
