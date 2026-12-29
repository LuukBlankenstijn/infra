locals {
  app_secrets     = yamldecode(var.app_secrets)
  netbird_secrets = yamldecode(var.netbird_secrets)

  ntfy_alertmanager_token = "tk_${random_string.ntfy_alertmanager_token.result}"

  secrets = {
    "netbird/server" = {
      store_encryption_key = random_bytes.netbird_store_encryption_key.base64
      session_cookie_key   = random_bytes.netbird_session_cookie_key.base64
      auth_secret          = random_password.netbird_auth_secret.result
    }
    "netbird/operator" = {
      api_key = local.netbird_secrets.api_token
    }
    "netbird/reverse-proxy" = {
      token = local.netbird_secrets.proxy_token
    }
    "frpc/frpc" = {
      token = var.frp_token
    }
    "authentik/authentik" = {
      secret_key      = local.app_secrets.authentik.secret_key
      bootstrap_token = random_password.authentik_bootstrap_token.result
      smtp_password   = local.app_secrets.authentik.smtp_password
    }
    "vaultwarden/vaultwarden" = {
      smtp_password = local.app_secrets.vaultwarden.smtp_password
    }
    "ntfy/ntfy" = {
      luuk_password              = random_password.ntfy_luuk.result
      luuk_password_hash         = random_password.ntfy_luuk.bcrypt_hash
      alertmanager_password_hash = random_password.ntfy_alertmanager.bcrypt_hash
      alertmanager_token         = local.ntfy_alertmanager_token
      edge_password_hash         = random_password.ntfy_edge.bcrypt_hash
      edge_token                 = var.ntfy_heartbeat_token
    }
    "observability/alertmanager" = {
      ntfy_token              = local.ntfy_alertmanager_token
      matrix_webhook_password = random_password.alerts_webhook.result
    }
    "home-assistant/mqtt" = {
      home_assistant_password = random_password.mqtt_home_assistant.result
      exporter_password       = random_password.mqtt_exporter.result
    }
    "pi-tunnel/frp" = {
      token      = var.frp_token
      secret_key = var.pi_tunnel_secret_key
    }
    "tunnelrs/keys" = {
      server   = local.app_secrets.tunnelrs.server_key
      operator = local.app_secrets.tunnelrs.operator_key
      ctl      = local.app_secrets.tunnelrs.ctl_key
    }
    "agents/home-assistant" = {
      token = local.app_secrets.agents.home_assistant_token
    }
    "agents/phone" = {
      token = local.app_secrets.agents.phone_token
    }
    "memo/relay" = {
      "cert.pem" = local.app_secrets.memo.relay_cert
      "key.pem"  = local.app_secrets.memo.relay_key
    }
    "memo/syncthing" = {
      api_key = random_password.memo_syncthing_api_key.result
    }
    "memo/calendar" = {
      caldav_password = local.app_secrets.memo.caldav_password
    }
    "garage/garage" = {
      rpc_secret  = random_bytes.garage_rpc_secret.hex
      admin_token = random_password.garage_admin_token.result
    }
    "agents/gateway" = {
      session_key       = random_bytes.agents_gateway_session_key.hex
      grafana_mcp_token = random_password.agents_grafana_mcp_token.result
      mail_mcp_token    = random_password.agents_mail_mcp_token.result
    }
    "matrix/synapse" = {
      signing_key                = "ed25519 a_1 ${trimsuffix(trimsuffix(random_bytes.synapse_signing_key.base64, "="), "=")}"
      macaroon_secret_key        = random_password.synapse["macaroon_secret_key"].result
      form_secret                = random_password.synapse["form_secret"].result
      registration_shared_secret = random_password.synapse["registration_shared_secret"].result
      luuk_password              = random_password.synapse["luuk_password"].result
      mas_secret                 = random_password.mas_matrix_secret.result
    }
    "matrix/appservices" = {
      for name, password in random_password.matrix_appservices : name => password.result
    }
    "matrix/mas" = {
      encryption    = random_bytes.mas_encryption.hex
      matrix_secret = random_password.mas_matrix_secret.result
      rsa_key       = tls_private_key.mas.private_key_pem
    }
    "matrix/alerts" = {
      webhook_password = random_password.alerts_webhook.result
    }
    "ci/github-app" = {
      github_app_id              = local.app_secrets.github_runners.app_id
      github_app_installation_id = local.app_secrets.github_runners.installation_id
      github_app_private_key     = local.app_secrets.github_runners.private_key
    }
    "mail/stalwart" = {
      metrics_password = random_password.stalwart_metrics.result
      smtp2go_username = local.app_secrets.smtp2go.username
      smtp2go_password = local.app_secrets.smtp2go.password
    }
    "mail/bulwark" = {
      session_secret = random_password.bulwark_session_secret.result
    }
  }

  namespace_policies = {
    for namespace in toset([for path, _ in local.secrets : split("/", path)[0]]) : namespace => [
      for path, _ in local.secrets : vault_policy.secret[path].name if split("/", path)[0] == namespace
    ]
  }
}

resource "vault_mount" "secret" {
  path        = "secret"
  type        = "kv-v2"
  description = "Application secrets that are generated here or copied from sops, one path per consuming namespace."
}

resource "vault_mount" "transit" {
  path        = "transit"
  type        = "transit"
  description = "Signing keys that never leave OpenBao, configured by 50_niks3-signing."
}

resource "random_bytes" "netbird_store_encryption_key" {
  length = 32
}

resource "random_bytes" "netbird_session_cookie_key" {
  length = 32
}

resource "random_password" "netbird_auth_secret" {
  length  = 64
  special = false
}

resource "random_password" "ntfy_luuk" {
  length  = 32
  special = false
}

resource "random_password" "ntfy_alertmanager" {
  length  = 32
  special = false
}

resource "random_password" "ntfy_edge" {
  length  = 32
  special = false
}

resource "random_string" "ntfy_alertmanager_token" {
  length  = 29
  upper   = false
  special = false
}

resource "random_password" "authentik_bootstrap_token" {
  length  = 64
  special = false
}

resource "random_password" "mqtt_home_assistant" {
  length  = 32
  special = false
}

resource "random_password" "memo_syncthing_api_key" {
  length  = 32
  special = false
}

resource "random_bytes" "garage_rpc_secret" {
  length = 32
}

resource "random_password" "garage_admin_token" {
  length  = 48
  special = false
}

resource "random_password" "mqtt_exporter" {
  length  = 32
  special = false
}

resource "random_bytes" "agents_gateway_session_key" {
  length = 32
}

resource "random_password" "agents_grafana_mcp_token" {
  length  = 64
  special = false
}

resource "random_password" "agents_mail_mcp_token" {
  length  = 64
  special = false
}

resource "random_bytes" "synapse_signing_key" {
  length = 32
}

resource "random_password" "synapse" {
  for_each = toset(["macaroon_secret_key", "form_secret", "registration_shared_secret", "luuk_password"])

  length  = 64
  special = false
}

resource "random_bytes" "mas_encryption" {
  length = 32
}

resource "random_password" "mas_matrix_secret" {
  length  = 64
  special = false
}

resource "random_password" "stalwart_metrics" {
  length  = 48
  special = false
}

resource "random_password" "bulwark_session_secret" {
  length  = 64
  special = false
}

resource "tls_private_key" "mas" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "random_password" "matrix_appservices" {
  for_each = toset([
    "alerts_as_token",
    "alerts_hs_token",
    "doublepuppet_as_token",
    "doublepuppet_hs_token",
    "signal_as_token",
    "signal_hs_token",
    "signal_pickle_key",
    "whatsapp_as_token",
    "whatsapp_hs_token",
    "whatsapp_pickle_key",
  ])

  length  = 64
  special = false
}

resource "random_password" "alerts_webhook" {
  length  = 64
  special = false
}

resource "vault_kv_secret_v2" "secret" {
  for_each = local.secrets

  mount     = vault_mount.secret.path
  name      = each.key
  data_json = jsonencode(each.value)
}

resource "vault_policy" "secret" {
  for_each = local.secrets

  name = "secret-${replace(each.key, "/", "-")}"

  policy = <<-EOT
    path "${vault_mount.secret.path}/data/${each.key}" {
      capabilities = ["read"]
    }

    path "${vault_mount.secret.path}/metadata/${each.key}" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "secret" {
  for_each = local.namespace_policies

  backend   = "kubernetes"
  role_name = "secret-${each.key}"

  bound_service_account_names      = ["*"]
  bound_service_account_namespaces = [each.key]

  token_policies = each.value
  token_ttl      = 3600
}

resource "vault_auth_backend" "oidc" {
  type        = "oidc"
  path        = "oidc"
  description = "Human login through Authentik, configured by 50_authentik-config."

  tune {
    listing_visibility = "unauth"
  }
}
