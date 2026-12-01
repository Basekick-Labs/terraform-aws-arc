# Configure the Arc that ../eks-complete deployed, with the basekick-labs/arc provider.
#
# In one terminal, from ../eks-complete:
#   $(terraform output -raw kubeconfig_command)
#   $(terraform output -raw port_forward_command)
#
# In another, from here:
#   export ARC_ENDPOINT=http://localhost:8000
#   export ARC_TOKEN=$(terraform -chdir=../eks-complete output -raw admin_token)
#   terraform init && terraform apply
#
# The port-forward reaches exactly one pod (writer-0): the provider must talk
# to one node for a whole run.

terraform {
  required_version = ">= 1.5"
  required_providers {
    arc = {
      source  = "basekick-labs/arc"
      version = "~> 0.1"
    }
  }
}

provider "arc" {}

data "arc_server" "this" {}

resource "arc_database" "metrics" {
  name = "metrics"

  # An example you will tear down: let destroy delete it and its data.
  force_destroy = true
}

resource "arc_token" "telegraf" {
  name        = "telegraf"
  description = "Telegraf agents, write only"
  permissions = ["write"]
}

resource "arc_token" "grafana" {
  name        = "grafana"
  description = "Grafana dashboards, read only"
  permissions = ["read"]
}

# Retention is cluster-wide once the cluster has adopted it: a fresh cluster
# does so once every node is up. Until then, skip it.
resource "arc_retention_policy" "metrics_raw" {
  count = contains(data.arc_server.this.seeded_policy_kinds, "retention") ? 1 : 0

  name           = "metrics-raw"
  database       = arc_database.metrics.name
  retention_days = 90
  is_active      = true
}

output "mode" {
  value = data.arc_server.this.mode
}

output "node" {
  value = data.arc_server.this.local_node_id
}

output "telegraf_token" {
  value     = arc_token.telegraf.value
  sensitive = true
}
