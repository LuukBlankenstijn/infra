locals {
  bulwark_host = "mail.luukblankenstijn.nl"
}

resource "authentik_property_mapping_provider_scope" "stalwart_mail" {
  name       = "Stalwart: mail"
  scope_name = "urn:ietf:params:oauth:scope:mail"
  expression = "return {\"mail_username\": request.user.email.split(\"@\")[0]}"
}

resource "authentik_property_mapping_provider_scope" "stalwart_full" {
  name       = "Stalwart: full"
  scope_name = "urn:stalwart:oauth:scope:full"
  expression = "return {}"
}

resource "random_password" "bulwark_client_secret" {
  length  = 64
  special = false
}

resource "authentik_provider_oauth2" "bulwark" {
  name               = "Bulwark"
  client_id          = "bulwark"
  client_secret      = random_password.bulwark_client_secret.result
  client_type        = "confidential"
  authorization_flow = data.authentik_flow.implicit_consent.id
  invalidation_flow  = data.authentik_flow.invalidation.id
  signing_key        = data.authentik_certificate_key_pair.self_signed.id
  property_mappings = concat(
    data.authentik_property_mapping_provider_scope.oidc.ids,
    [
      data.authentik_property_mapping_provider_scope.offline_access.id,
      authentik_property_mapping_provider_scope.stalwart_mail.id,
      authentik_property_mapping_provider_scope.stalwart_full.id,
    ],
  )

  include_claims_in_id_token = true
  grant_types                = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "regex"
      url               = "https://${replace(local.bulwark_host, ".", "\\.")}/.*"
      redirect_uri_type = "authorization"
    },
  ]
}

resource "authentik_application" "bulwark" {
  name              = "Mail"
  slug              = "bulwark"
  protocol_provider = authentik_provider_oauth2.bulwark.id
  meta_launch_url   = "https://${local.bulwark_host}"
}

resource "authentik_policy_binding" "bulwark_admins" {
  target = authentik_application.bulwark.uuid
  group  = authentik_group.infra_admins.id
  order  = 0
}

resource "vault_kv_secret_v2" "bulwark" {
  mount = vault_mount.authentik.path
  name  = "mail/bulwark"

  data_json = jsonencode({
    client_id     = authentik_provider_oauth2.bulwark.client_id
    client_secret = random_password.bulwark_client_secret.result
    issuer        = "${var.authentik_url}/application/o/${authentik_application.bulwark.slug}/"
  })
}

resource "vault_policy" "bulwark" {
  name = "authentik-mail-bulwark"

  policy = <<-EOT
    path "${vault_mount.authentik.path}/data/${vault_kv_secret_v2.bulwark.name}" {
      capabilities = ["read"]
    }

    path "${vault_mount.authentik.path}/metadata/${vault_kv_secret_v2.bulwark.name}" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "bulwark" {
  backend   = "kubernetes"
  role_name = "authentik-mail"

  bound_service_account_names      = ["*"]
  bound_service_account_namespaces = ["mail"]

  token_policies = [vault_policy.bulwark.name]
  token_ttl      = 3600
}
