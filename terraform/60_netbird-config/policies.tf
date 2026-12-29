locals {
  admin_destinations = {
    servers        = netbird_group.servers.id
    kubernetes-api = netbird_group.kubernetes_api.id
    ollama         = netbird_group.ollama.id
    printer        = netbird_group.printer.id
    mcp            = netbird_group.mcp.id
  }
}

resource "netbird_policy" "admins_to" {
  for_each = local.admin_destinations

  name        = "admins-to-${each.key}"
  description = "Admins reach ${each.key}; it cannot initiate back"
  enabled     = true

  rule {
    name          = "admins-to-${each.key}"
    enabled       = true
    action        = "accept"
    bidirectional = false
    protocol      = "all"
    sources       = [netbird_group.admins.id]
    destinations  = [each.value]
  }
}

resource "netbird_policy" "admins_to_admins" {
  name        = "admins-to-admins"
  description = "Admin devices reach each other"
  enabled     = true

  rule {
    name          = "admins-to-admins"
    enabled       = true
    action        = "accept"
    bidirectional = true
    protocol      = "all"
    sources       = [netbird_group.admins.id]
    destinations  = [netbird_group.admins.id]
  }
}

resource "netbird_policy" "mcp_to_phone" {
  name        = "mcp-to-phone"
  description = "The MCP gateway reaches the MCP server on the phone"
  enabled     = true

  rule {
    name          = "mcp-to-phone"
    enabled       = true
    action        = "accept"
    bidirectional = false
    protocol      = "tcp"
    ports         = ["8080"]
    sources       = [netbird_group.mcp.id]
    destinations  = [netbird_group.phone.id]
  }
}
