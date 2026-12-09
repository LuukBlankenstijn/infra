locals {
  signature_name = "cache.luukblankenstijn.nl-1"
  public_key     = "${local.signature_name}:${vault_transit_secret_backend_key.niks3.keys[0].public_key}"
  signing_dir    = "${path.module}/../../flux/50_apps/niks3/signing"
  token_ttl      = 24 * 60 * 60
}

resource "vault_transit_secret_backend_key" "niks3" {
  backend = "transit"
  name    = "niks3"
  type    = "ed25519"
}

resource "vault_policy" "signer" {
  name = "niks3-signer"

  policy = <<-EOT
    path "transit/sign/${vault_transit_secret_backend_key.niks3.name}" {
      capabilities = ["update"]
    }
  EOT
}

resource "vault_token_auth_backend_role" "signer" {
  role_name               = "niks3-signer"
  allowed_policies        = [vault_policy.signer.name]
  orphan                  = true
  renewable               = false
  token_no_default_policy = true
  token_explicit_max_ttl  = local.token_ttl
}

resource "vault_policy" "token_issuer" {
  name = "niks3-token-issuer"

  policy = <<-EOT
    path "auth/token/create/${vault_token_auth_backend_role.signer.role_name}" {
      capabilities = ["update"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "token_issuer" {
  backend   = "kubernetes"
  role_name = "niks3-signer"

  bound_service_account_names      = ["niks3-signer"]
  bound_service_account_namespaces = ["niks3"]

  token_policies = [vault_policy.token_issuer.name]
  token_ttl      = 3600
}

resource "local_file" "public_key" {
  filename        = "${local.signing_dir}/public-key"
  content         = local.public_key
  file_permission = "0644"
}

resource "local_file" "signature_name" {
  filename        = "${local.signing_dir}/signature-name"
  content         = local.signature_name
  file_permission = "0644"
}
