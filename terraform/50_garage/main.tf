locals {
  s3_endpoint = "garage.garage.svc.cluster.local:3900"
  s3_region   = "garage"

  buckets = {
    niks3    = { namespace = "niks3", consumer = "niks3" }
    stalwart = { namespace = "mail", consumer = "stalwart" }
  }

  namespace_policies = {
    for namespace in toset([for bucket in local.buckets : bucket.namespace]) : namespace => [
      for name, bucket in local.buckets :
      vault_policy.bucket_read[name].name if bucket.namespace == namespace
    ]
  }
}

data "garage_cluster_status" "garage" {}

resource "garage_layout_node" "garage_0" {
  node_id  = one([for node in data.garage_cluster_status.garage.nodes : node.id if node.hostname == "garage-0"])
  zone     = "home"
  capacity = 75 * 1024 * 1024 * 1024
}

resource "garage_bucket" "this" {
  for_each = local.buckets

  global_alias = each.key

  depends_on = [garage_layout_node.garage_0]
}

resource "garage_key" "this" {
  for_each = local.buckets

  name          = each.key
  never_expires = true

  depends_on = [garage_layout_node.garage_0]
}

resource "garage_bucket_permission" "this" {
  for_each = local.buckets

  bucket_id     = garage_bucket.this[each.key].id
  access_key_id = garage_key.this[each.key].id
  read          = true
  write         = true
}

resource "vault_mount" "garage" {
  path        = "garage"
  type        = "kv-v2"
  description = "Garage access keys, one path per consuming namespace."
}

resource "vault_kv_secret_v2" "credentials" {
  for_each = local.buckets

  mount = vault_mount.garage.path
  name  = "${each.value.namespace}/${each.value.consumer}"

  data_json = jsonencode({
    bucket            = garage_bucket.this[each.key].global_alias
    access_key_id     = garage_key.this[each.key].id
    secret_access_key = garage_key.this[each.key].secret_access_key
    region            = local.s3_region
    endpoint          = local.s3_endpoint
  })
}

resource "vault_policy" "bucket_read" {
  for_each = local.buckets

  name = "garage-${each.value.namespace}-${each.value.consumer}"

  policy = <<-EOT
    path "${vault_mount.garage.path}/data/${each.value.namespace}/${each.value.consumer}" {
      capabilities = ["read"]
    }

    path "${vault_mount.garage.path}/metadata/${each.value.namespace}/${each.value.consumer}" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "namespace" {
  for_each = local.namespace_policies

  backend   = "kubernetes"
  role_name = "garage-${each.key}"

  bound_service_account_names      = ["*"]
  bound_service_account_namespaces = [each.key]

  token_policies = each.value
  token_ttl      = 3600
}
