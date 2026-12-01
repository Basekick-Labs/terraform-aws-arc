output "namespace" {
  description = "Namespace Arc runs in."
  value       = local.namespace
}

output "release_name" {
  description = "Helm release name."
  value       = helm_release.arc.name
}

output "storage_mode" {
  description = "\"s3\" or \"local\"."
  value       = var.storage_mode
}

output "writer_service" {
  description = "In-cluster address of the writer (ingest) Service."
  value       = "${var.release_name}-writer.${local.namespace}.svc.cluster.local:8000"
}

output "reader_service" {
  description = "In-cluster address of the reader (query) Service."
  value       = "${var.release_name}-reader.${local.namespace}.svc.cluster.local:8000"
}

output "admin_pod" {
  description = "The pod the Terraform provider and operators should talk to: one node, for a whole run."
  value       = local.writer_pod_0
}

output "admin_address" {
  description = "In-cluster address of the admin pod (writer-0), through the writer headless Service."
  value       = "${local.writer_pod_0}.${local.writer_headless}.${local.namespace}.svc.cluster.local:8000"
}

output "admin_port_forward_command" {
  description = "Reach the admin pod from your machine; then point the arc provider at http://localhost:8000."
  value       = "kubectl -n ${local.namespace} port-forward pod/${local.writer_pod_0} 8000:8000"
}

output "admin_load_balancer_hostname" {
  description = "Hostname of the admin load balancer, when admin_load_balancer is set. It can take a few minutes to resolve after the first apply."
  value       = try(kubernetes_service_v1.admin[0].status[0].load_balancer[0].ingress[0].hostname, null)
}

output "admin_token" {
  description = "The admin token Arc was bootstrapped with. Valid only when the cluster was installed on empty volumes: Arc ignores the bootstrap token once its auth database has tokens."
  value       = random_password.bootstrap_token.result
  sensitive   = true
}

output "bucket_name" {
  description = "S3 bucket (s3 mode)."
  value       = local.bucket_name
}

output "bucket_arn" {
  description = "S3 bucket ARN (s3 mode)."
  value       = local.bucket_arn
}

output "iam_role_arn" {
  description = "IAM role Arc's pods use for S3 (s3 mode)."
  value       = try(aws_iam_role.arc[0].arn, null)
}

output "storage_class" {
  description = "StorageClass of Arc's volumes."
  value       = local.storage_class
}

output "chart_values" {
  description = "The values the module passes to the arc-enterprise chart, before helm_values (no secrets: those are referenced by Secret name). Useful for debugging and for helm template."
  value       = yamlencode(local.values)
}
