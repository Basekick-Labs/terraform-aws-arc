# A VPC, an EKS cluster and Arc Enterprise, from nothing.
#
#   terraform init
#   terraform apply -var license_key=ARC-ENT-... [-var storage_mode=local]
#
# Then reach Arc with the port-forward command this prints, and configure it
# from ../configure-arc with the basekick-labs/arc provider.
#
# Tearing down: `terraform destroy` removes Arc, its namespace and the
# cluster. With storage_mode = "local", Arc's volumes are kept (Retain) on
# purpose; delete them by tag afterwards if you are done with the data:
#   aws ec2 describe-volumes --filters Name=tag:basekick.net/arc-release,Values=arc.arc

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.30"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6"
    }
  }
}

variable "region" {
  type    = string
  default = "us-east-2"
}

variable "name" {
  description = "Name for the VPC and the EKS cluster."
  type        = string
  default     = "arc"
}

variable "storage_mode" {
  description = "\"s3\" (shared object storage) or \"local\" (local storage with peer replication)."
  type        = string
  default     = "s3"
}

variable "license_key" {
  type      = string
  sensitive = true
}

variable "multi_writer" {
  description = "s3 mode: every writer takes writes (needs the shared_storage_multi_writer license feature)."
  type        = bool
  default     = true
}

variable "arc_version" {
  description = "Arc image tag: 27.01.1 or later."
  type        = string
  default     = "27.01.1"
}

variable "arc_image" {
  type    = string
  default = "ghcr.io/basekick-labs/arc"
}

variable "chart_path" {
  description = "Local arc-enterprise chart, for testing unreleased charts."
  type        = string
  default     = null
}

variable "telemetry_enabled" {
  type    = bool
  default = true
}

variable "tags" {
  type    = map(string)
  default = {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = var.tags
  }
}

data "aws_availability_zones" "available" {
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

# ---------------------------------------------------------------------------
# Network: three AZs, one NAT gateway, and an S3 gateway endpoint so Arc's
# data does not go through the NAT gateway.
# ---------------------------------------------------------------------------

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = var.name
  cidr = "10.40.0.0/16"
  azs  = local.azs

  private_subnets = ["10.40.0.0/19", "10.40.32.0/19", "10.40.64.0/19"]
  public_subnets  = ["10.40.96.0/22", "10.40.100.0/22", "10.40.104.0/22"]

  enable_nat_gateway = true
  single_nat_gateway = true

  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
}

module "s3_endpoint" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 6.0"

  vpc_id = module.vpc.vpc_id
  endpoints = {
    s3 = {
      service         = "s3"
      service_type    = "Gateway"
      route_table_ids = module.vpc.private_route_table_ids
    }
  }
}

# ---------------------------------------------------------------------------
# EKS: one managed node group per AZ, so every zonal EBS volume always has a
# node in its zone. Pod Identity for the EBS CSI driver and for Arc.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  name_prefix        = "${var.name}-ebs-csi-"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.name
  kubernetes_version = "1.33"

  endpoint_public_access                   = true
  enable_cluster_creator_admin_permissions = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni = {
      before_compute = true
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = aws_iam_role.ebs_csi.arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  eks_managed_node_groups = { for i, az in local.azs : "arc-${substr(az, -1, 1)}" => {
    subnet_ids     = [module.vpc.private_subnets[i]]
    ami_type       = "AL2023_ARM_64_STANDARD"
    instance_types = ["m7g.xlarge"]
    min_size       = 1
    max_size       = 2
    desired_size   = 1
    # Pods must not fall back to the node's IAM role through IMDS.
    metadata_options = {
      http_endpoint               = "enabled"
      http_tokens                 = "required"
      http_put_response_hop_limit = 1
    }
  } }
}

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
    }
  }
}

# ---------------------------------------------------------------------------
# Arc
# ---------------------------------------------------------------------------

module "arc" {
  source = "../.."

  cluster_name      = module.eks.cluster_name
  storage_mode      = var.storage_mode
  license_key       = var.license_key
  multi_writer      = var.multi_writer
  arc_image         = var.arc_image
  arc_version       = var.arc_version
  chart_path        = var.chart_path
  telemetry_enabled = var.telemetry_enabled
  tags              = var.tags

  # Destroying the example also removes Arc's data.
  force_destroy_bucket = true

  depends_on = [module.eks]
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "port_forward_command" {
  value = module.arc.admin_port_forward_command
}

output "admin_token" {
  value     = module.arc.admin_token
  sensitive = true
}

output "bucket_name" {
  value = module.arc.bucket_name
}
