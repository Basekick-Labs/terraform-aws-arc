# Arc Enterprise on Amazon EKS

A Terraform and OpenTofu module that deploys [Arc Enterprise](https://basekick.net/enterprise) into an existing Amazon EKS cluster, in either cluster layout:

- **`storage_mode = "s3"`**: every node reads and writes one S3 bucket (shared object storage). By default every writer takes writes (multi-writer). The module creates the bucket and an IAM role for the pods, with EKS Pod Identity or IRSA.
- **`storage_mode = "local"`**: each node keeps its data on its own encrypted gp3 EBS volume, and the nodes replicate files peer to peer (local storage with peer replication).

It installs the `arc-enterprise` Helm chart with a namespace, a ServiceAccount, Secrets for the license, admin token and cluster secret, a gp3 StorageClass, and anti-affinity so pods spread across nodes and zones. To configure Arc once it runs (databases, tokens, retention, RBAC), use the [`basekick-labs/arc` provider](https://registry.terraform.io/providers/basekick-labs/arc/latest).

Requires Arc 27.01.1 or later and an Arc Enterprise license. The module installs the published `arc-enterprise` chart (`oci://ghcr.io/basekick-labs/charts`, 0.6.0 by default), and `arc_version` is required: single-writer shared storage, cluster-wide retention and continuous queries, and database operations from any node need 27.01.1.

## Usage

```hcl
module "arc" {
  source  = "basekick-labs/arc/aws"
  version = "~> 0.1"

  cluster_name = "my-eks"
  storage_mode = "s3"
  license_key  = var.arc_license_key
  arc_version  = "27.01.1"
}
```

The caller configures the `aws`, `kubernetes` and `helm` providers for the cluster. [`examples/eks-complete`](examples/eks-complete) builds a VPC, an EKS cluster and Arc from nothing; [`examples/configure-arc`](examples/configure-arc) then configures that Arc with the `basekick-labs/arc` provider.

## Cluster prerequisites

- **EBS CSI driver** add-on (`aws-ebs-csi-driver`) with its IAM role. Writers always have a volume, in both modes: the write-ahead log in `s3` mode, all the data in `local` mode.
- **EKS Pod Identity agent** add-on (`eks-pod-identity-agent`) for `iam_mode = "pod_identity"`, the default in `s3` mode. The module checks for it at plan time. For IRSA, set `iam_mode = "irsa"` and `oidc_provider_arn`.
- **Enough nodes**: two pods of the same role never share a node, so `writers = 3` needs three nodes, and the module prefers to put them in different zones. Each writer's EBS volume is zonal: a node group per zone keeps a node in every zone that holds a volume.
- **Egress to `enterprise.basekick.net`** for license activation.
- **AWS Load Balancer Controller 2.6.0 or later**, only if you set `admin_load_balancer`. Older controllers do not enforce `admin_allowed_cidrs` on NLBs with IP targets.

## Reaching Arc

The writer Service (ingest) and the reader Service (queries) are `ClusterIP` by default.

For administration, the Terraform provider and operators should talk to **one** node: cluster nodes apply each other's changes with a short lag, so a load balancer that spreads requests can make a resource you just created look missing. The module's admin node is `writer-0`:

```bash
$(terraform output -raw admin_port_forward_command)   # kubectl port-forward pod/<release>-writer-0 8000:8000
export ARC_ENDPOINT=http://localhost:8000
export ARC_TOKEN=$(terraform output -raw admin_token)
```

`admin_load_balancer = "internal"` puts writer-0 behind an internal NLB instead, restricted to `admin_allowed_cidrs`, which the module requires to be non-empty. `"internet-facing"` also requires `admin_certificate_arn`, an ACM certificate for the NLB's TLS listener, because the admin token must not cross the internet unencrypted.

On a cluster with a primary writer (`storage_mode = "local"`, or `multi_writer = false`), writer-0 is not always the primary: after a failover the provider refuses database operations on it and names the primary. Port-forward to that pod instead.

## Things to know

- **Secrets are in Terraform state.** The license key, the admin token and the cluster secret never appear in Helm values or in plans, but Terraform state holds them. Use an encrypted state backend.
- **The admin token is applied on first install only.** Arc takes the bootstrap token only into an empty auth database. If Arc is reinstalled onto volumes that already hold an auth database (kept by `Retain`, or with `create_namespace = false` and a `helm uninstall` outside Terraform), `admin_token` is not valid; use the old token, or delete the volumes for a clean install.
- **Volume sizes cannot be changed by editing the variables.** StatefulSet volume claims are immutable. Expand the PersistentVolumeClaims with `kubectl` (the StorageClass allows expansion), then update the variable to match.
- **`multi_writer = true` needs the `shared_storage_multi_writer` license feature.** Without it Arc exits at startup and the Helm release times out. Use `multi_writer = false` for one primary writer and standbys.
- **Versioning is off on the bucket.** Arc rewrites files as it compacts them, so versioning would keep every replaced file. Incomplete multipart uploads are removed after 7 days.
- **Every Arc pod activates the license.** Writers, readers and the compactor each count as a machine against the key's activation limit, and a restarted pod can activate again. If pods log `license activation failed: HTTP 403`, free activations for the key.
- **If the first install times out**, Helm keeps the release while Terraform does not record it, and the next apply fails with `cannot re-use a name that is still in use`. Once the pods are running, import it: `terraform import module.arc.helm_release.arc <namespace>/<release_name>`, then apply.
- **What `terraform destroy` removes.** The namespace, and with it every PersistentVolumeClaim. In `storage_mode = "local"` the volumes hold the data, so the StorageClass uses `Retain` by default: the EBS volumes stay (find them by the `basekick.net/arc-release` tag) until you delete them. In `s3` mode the volumes hold only the write-ahead log and scratch space and are deleted. The bucket is deleted only when empty: a bucket with data stops the destroy with `BucketNotEmpty` unless `force_destroy_bucket = true`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.5 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.0 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | >= 2.15 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | >= 2.30 |
| <a name="requirement_random"></a> [random](#requirement\_random) | >= 3.6 |
| <a name="requirement_time"></a> [time](#requirement\_time) | >= 0.11 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.0 |
| <a name="provider_helm"></a> [helm](#provider\_helm) | >= 2.15 |
| <a name="provider_kubernetes"></a> [kubernetes](#provider\_kubernetes) | >= 2.30 |
| <a name="provider_random"></a> [random](#provider\_random) | >= 3.6 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |
| <a name="provider_time"></a> [time](#provider\_time) | >= 0.11 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_eks_pod_identity_association.arc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eks_pod_identity_association) | resource |
| [aws_iam_role.arc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.arc_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_s3_bucket.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [helm_release.arc](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [kubernetes_namespace_v1.this](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/namespace_v1) | resource |
| [kubernetes_secret_v1.bootstrap_token](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.license](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.shared_secret](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_service_account_v1.arc](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/service_account_v1) | resource |
| [kubernetes_service_v1.admin](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/service_v1) | resource |
| [kubernetes_storage_class_v1.gp3](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/storage_class_v1) | resource |
| [random_id.bucket](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/id) | resource |
| [random_password.bootstrap_token](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/password) | resource |
| [random_password.shared_secret](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/password) | resource |
| [terraform_data.preconditions](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [time_sleep.pod_identity_propagation](https://registry.terraform.io/providers/hashicorp/time/latest/docs/resources/sleep) | resource |
| [aws_iam_policy_document.assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.tls_only](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_s3_bucket.existing](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/s3_bucket) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_admin_allowed_cidrs"></a> [admin\_allowed\_cidrs](#input\_admin\_allowed\_cidrs) | Source CIDRs allowed to reach the admin load balancer. Required when admin\_load\_balancer is set: an empty list would allow everyone. | `list(string)` | `[]` | no |
| <a name="input_admin_certificate_arn"></a> [admin\_certificate\_arn](#input\_admin\_certificate\_arn) | ACM certificate for the admin load balancer's TLS listener. Required for "internet-facing" (Arc's API carries the admin token). | `string` | `null` | no |
| <a name="input_admin_load_balancer"></a> [admin\_load\_balancer](#input\_admin\_load\_balancer) | Expose writer-0, the admin node for the Terraform provider and operators, through an NLB: null (none; use kubectl port-forward), "internal" or "internet-facing". Needs the AWS Load Balancer Controller. | `string` | `null` | no |
| <a name="input_arc_image"></a> [arc\_image](#input\_arc\_image) | Container image repository for Arc. | `string` | `"ghcr.io/basekick-labs/arc"` | no |
| <a name="input_arc_version"></a> [arc\_version](#input\_arc\_version) | Arc image tag: 27.01.1 or later. The chart's own default image (26.09.4) lacks features the module relies on. | `string` | n/a | yes |
| <a name="input_bucket_name"></a> [bucket\_name](#input\_bucket\_name) | S3 bucket name. Null with create\_bucket = true generates one. | `string` | `null` | no |
| <a name="input_bucket_prefix"></a> [bucket\_prefix](#input\_bucket\_prefix) | Key prefix for Arc's data inside the bucket. Empty for the bucket root. | `string` | `""` | no |
| <a name="input_bucket_region"></a> [bucket\_region](#input\_bucket\_region) | Region of an existing bucket (create\_bucket = false) when it is not the provider's region. Null reads it from the bucket. | `string` | `null` | no |
| <a name="input_chart_path"></a> [chart\_path](#input\_chart\_path) | Local path to an arc-enterprise chart directory. Overrides chart\_repository and chart\_version; meant for testing unreleased charts. | `string` | `null` | no |
| <a name="input_chart_repository"></a> [chart\_repository](#input\_chart\_repository) | Helm repository holding the arc-enterprise chart. OCI by default. | `string` | `"oci://ghcr.io/basekick-labs/charts"` | no |
| <a name="input_chart_version"></a> [chart\_version](#input\_chart\_version) | arc-enterprise chart version. | `string` | `"0.6.0"` | no |
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | Name of the existing EKS cluster to deploy Arc into. | `string` | n/a | yes |
| <a name="input_compactor_enabled"></a> [compactor\_enabled](#input\_compactor\_enabled) | Run the compactor (one pod). | `bool` | `true` | no |
| <a name="input_compactor_volume_size"></a> [compactor\_volume\_size](#input\_compactor\_volume\_size) | Compactor volume. s3 mode: scratch space. local mode: a full replica. Null picks 50Gi for s3 and the writer size for local. | `string` | `null` | no |
| <a name="input_create_bucket"></a> [create\_bucket](#input\_create\_bucket) | Create the S3 bucket. Set false and give bucket\_name to use one you have. | `bool` | `true` | no |
| <a name="input_create_namespace"></a> [create\_namespace](#input\_create\_namespace) | Create the namespace. Set false to deploy into one that exists. | `bool` | `true` | no |
| <a name="input_extra_env"></a> [extra\_env](#input\_extra\_env) | Extra environment variables for every Arc pod, as a map of name to value (for example ARC\_LOG\_LEVEL). Settings the module manages should not be overridden. | `map(string)` | `{}` | no |
| <a name="input_force_destroy_bucket"></a> [force\_destroy\_bucket](#input\_force\_destroy\_bucket) | Let terraform destroy delete a bucket that still holds data. | `bool` | `false` | no |
| <a name="input_governance_enabled"></a> [governance\_enabled](#input\_governance\_enabled) | Turn on query governance (per-token query limits; needs the query\_governance license feature). | `bool` | `false` | no |
| <a name="input_helm_timeout"></a> [helm\_timeout](#input\_helm\_timeout) | Seconds Helm waits for every pod to become ready. | `number` | `1200` | no |
| <a name="input_helm_values"></a> [helm\_values](#input\_helm\_values) | Extra values YAML documents for the chart, merged after the module's own. An escape hatch; keys the module sets for storage, secrets and identity should not be overridden. | `list(string)` | `[]` | no |
| <a name="input_iam_mode"></a> [iam\_mode](#input\_iam\_mode) | How Arc's pods get AWS credentials for S3: "pod\_identity" (EKS Pod Identity; needs the eks-pod-identity-agent add-on) or "irsa" (needs oidc\_provider\_arn). | `string` | `"pod_identity"` | no |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | KMS key for bucket encryption. Null uses SSE-S3. | `string` | `null` | no |
| <a name="input_license_key"></a> [license\_key](#input\_license\_key) | Arc Enterprise license key (ARC-ENT-...). Stored in a Kubernetes Secret, never in Helm values. Leave null and set license\_secret\_name to use a Secret you manage. | `string` | `null` | no |
| <a name="input_license_secret_name"></a> [license\_secret\_name](#input\_license\_secret\_name) | Name of an existing Secret in the namespace with the key "license-key". Used instead of license\_key. | `string` | `null` | no |
| <a name="input_multi_writer"></a> [multi\_writer](#input\_multi\_writer) | s3 mode: every writer takes writes. Needs the shared\_storage\_multi\_writer license feature; without it Arc exits at startup. false: one primary writer, the others are standbys. | `bool` | `true` | no |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | Kubernetes namespace for Arc. | `string` | `"arc"` | no |
| <a name="input_node_selector"></a> [node\_selector](#input\_node\_selector) | Node selector for every Arc pod. | `map(string)` | `{}` | no |
| <a name="input_oidc_provider_arn"></a> [oidc\_provider\_arn](#input\_oidc\_provider\_arn) | The cluster's IAM OIDC provider ARN, for iam\_mode = "irsa". | `string` | `null` | no |
| <a name="input_reader_service_type"></a> [reader\_service\_type](#input\_reader\_service\_type) | Kubernetes Service type for the reader (query) Service: ClusterIP or NodePort. | `string` | `"ClusterIP"` | no |
| <a name="input_reader_volume_size"></a> [reader\_volume\_size](#input\_reader\_volume\_size) | Reader volume (local mode only: a full replica of the data). | `string` | `"100Gi"` | no |
| <a name="input_readers"></a> [readers](#input\_readers) | Reader pods, for query throughput. | `number` | `2` | no |
| <a name="input_release_name"></a> [release\_name](#input\_release\_name) | Helm release name. Pods are named <release\_name>-writer-0 and so on. | `string` | `"arc"` | no |
| <a name="input_resources"></a> [resources](#input\_resources) | Per-role Kubernetes resources, as {writer = {requests = {...}, limits = {...}}, reader = ..., compactor = ...}. Null keeps the chart defaults. | `any` | `null` | no |
| <a name="input_spread_across_zones"></a> [spread\_across\_zones](#input\_spread\_across\_zones) | Prefer placing pods of a role in different availability zones. Pods of a role always need different nodes, whatever this is set to. | `bool` | `true` | no |
| <a name="input_storage_class"></a> [storage\_class](#input\_storage\_class) | StorageClass for Arc's volumes. Null creates an encrypted gp3 class named <release\_name>-gp3 (needs the EBS CSI driver add-on). | `string` | `null` | no |
| <a name="input_storage_mode"></a> [storage\_mode](#input\_storage\_mode) | "s3": every node reads and writes one S3 bucket (shared object storage). "local": each node keeps Parquet on its own EBS volume and replicates peer to peer (local storage with peer replication). | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags for the AWS resources the module creates (bucket, IAM role, and, through the module's StorageClass and the admin load balancer, the EBS volumes and the NLB). | `map(string)` | `{}` | no |
| <a name="input_telemetry_enabled"></a> [telemetry\_enabled](#input\_telemetry\_enabled) | Let Arc send anonymous usage telemetry. | `bool` | `true` | no |
| <a name="input_tolerations"></a> [tolerations](#input\_tolerations) | Tolerations for every Arc pod. | `list(any)` | `[]` | no |
| <a name="input_volume_reclaim_policy"></a> [volume\_reclaim\_policy](#input\_volume\_reclaim\_policy) | Reclaim policy of the module's StorageClass. Null picks Retain for storage\_mode = "local" (the volumes hold the data, so destroying the module or its namespace must not delete it) and Delete for "s3" (the volumes hold only the write-ahead log and scratch space). | `string` | `null` | no |
| <a name="input_writer_service_type"></a> [writer\_service\_type](#input\_writer\_service\_type) | Kubernetes Service type for the writer (ingest) Service: ClusterIP or NodePort. To expose it through a load balancer, put one you configure (TLS, source ranges) in front, or pass Service settings through helm\_values. | `string` | `"ClusterIP"` | no |
| <a name="input_writer_volume_size"></a> [writer\_volume\_size](#input\_writer\_volume\_size) | Writer volume. s3 mode: the WAL only. local mode: WAL and all Parquet. Cannot be changed after install by editing this value; expand the PVCs instead. | `string` | `null` | no |
| <a name="input_writers"></a> [writers](#input\_writers) | Writer pods. 3 or more for high availability; 1 for development. 2 is refused: it leaves no quorum after one loss. | `number` | `3` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_admin_address"></a> [admin\_address](#output\_admin\_address) | In-cluster address of the admin pod (writer-0), through the writer headless Service. |
| <a name="output_admin_load_balancer_hostname"></a> [admin\_load\_balancer\_hostname](#output\_admin\_load\_balancer\_hostname) | Hostname of the admin load balancer, when admin\_load\_balancer is set. It can take a few minutes to resolve after the first apply. |
| <a name="output_admin_pod"></a> [admin\_pod](#output\_admin\_pod) | The pod the Terraform provider and operators should talk to: one node, for a whole run. |
| <a name="output_admin_port_forward_command"></a> [admin\_port\_forward\_command](#output\_admin\_port\_forward\_command) | Reach the admin pod from your machine; then point the arc provider at http://localhost:8000. |
| <a name="output_admin_token"></a> [admin\_token](#output\_admin\_token) | The admin token Arc was bootstrapped with. Valid only when the cluster was installed on empty volumes: Arc ignores the bootstrap token once its auth database has tokens. |
| <a name="output_bucket_arn"></a> [bucket\_arn](#output\_bucket\_arn) | S3 bucket ARN (s3 mode). |
| <a name="output_bucket_name"></a> [bucket\_name](#output\_bucket\_name) | S3 bucket (s3 mode). |
| <a name="output_chart_values"></a> [chart\_values](#output\_chart\_values) | The values the module passes to the arc-enterprise chart, before helm\_values (no secrets: those are referenced by Secret name). Useful for debugging and for helm template. |
| <a name="output_iam_role_arn"></a> [iam\_role\_arn](#output\_iam\_role\_arn) | IAM role Arc's pods use for S3 (s3 mode). |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Namespace Arc runs in. |
| <a name="output_reader_service"></a> [reader\_service](#output\_reader\_service) | In-cluster address of the reader (query) Service. |
| <a name="output_release_name"></a> [release\_name](#output\_release\_name) | Helm release name. |
| <a name="output_storage_class"></a> [storage\_class](#output\_storage\_class) | StorageClass of Arc's volumes. |
| <a name="output_storage_mode"></a> [storage\_mode](#output\_storage\_mode) | "s3" or "local". |
| <a name="output_writer_service"></a> [writer\_service](#output\_writer\_service) | In-cluster address of the writer (ingest) Service. |
<!-- END_TF_DOCS -->

## License

[MPL-2.0](LICENSE)
