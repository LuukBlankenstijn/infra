locals {
  jmap_using  = ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"]
  mcp_account = "me@lubla.nl"
  mcp_account_id = one([
    for account in data.restful_resource.accounts.output.methodResponses[0][1].list :
    account.id if account.emailAddress == local.mcp_account
  ])
  credential_permissions = [
    "sysAccountPasswordUpdate",
    "sysAccountSettingsUpdate",
    "sysApiKeyCreate",
    "sysApiKeyUpdate",
    "sysAppPasswordCreate",
    "sysAppPasswordUpdate",
    "sysOAuthClientCreate",
    "sysOAuthClientUpdate",
    "sysPasskeyCreate",
    "sysPasskeyUpdate",
  ]
}

data "restful_resource" "accounts" {
  id     = "/jmap"
  method = "POST"

  body = {
    using       = local.jmap_using
    methodCalls = [["x:Account/get", { ids = null, properties = ["id", "emailAddress"] }, "0"]]
  }
}

resource "restful_operation" "mcp_api_key" {
  path                 = "/jmap"
  method               = "POST"
  use_sensitive_output = true

  body = {
    using = local.jmap_using
    methodCalls = [["x:ApiKey/set", {
      accountId = local.mcp_account_id
      create = { key = {
        description = "MCP gateway"
        permissions = {
          "@type"     = "Disable"
          permissions = { for permission in local.credential_permissions : permission => true }
        }
      } }
    }, "0"]]
  }

  delete_method = "POST"
  delete_path   = "/jmap"
  delete_body_raw = jsonencode({
    using = local.jmap_using
    methodCalls = [["x:ApiKey/set", {
      accountId = local.mcp_account_id
      destroy   = ["$(body.methodResponses.0.1.created.key.id)"]
    }, "0"]]
  })

  lifecycle {
    precondition {
      condition     = local.mcp_account_id != null
      error_message = "Stalwart has no account ${local.mcp_account}; sign in to Bulwark once so it is created."
    }
  }
}

resource "vault_kv_secret_v2" "mcp" {
  mount = "secret"
  name  = "agents/stalwart"

  data_json = jsonencode({
    api_key = restful_operation.mcp_api_key.sensitive_output.methodResponses[0][1].created.key.secret
  })
}

resource "vault_policy" "mcp" {
  name = "stalwart-agents-stalwart"

  policy = <<-EOT
    path "secret/data/${vault_kv_secret_v2.mcp.name}" {
      capabilities = ["read"]
    }

    path "secret/metadata/${vault_kv_secret_v2.mcp.name}" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "agents" {
  backend   = "kubernetes"
  role_name = "stalwart-agents"

  bound_service_account_names      = ["*"]
  bound_service_account_namespaces = ["agents"]

  token_policies = [vault_policy.mcp.name]
  token_ttl      = 3600
}
