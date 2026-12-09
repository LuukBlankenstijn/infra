terraform {
  required_version = ">= 1.11"

  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.10"
    }
    garage = {
      source  = "vhco-pro/garage"
      version = "~> 0.1.5"
    }
  }
}

provider "vault" {
  address = var.bao_address

  auth_login {
    path = "auth/kubernetes/login"
    parameters = {
      role = var.bao_role
      jwt  = var.bao_jwt
    }
  }
}

data "vault_kv_secret_v2" "garage" {
  mount = "secret"
  name  = "garage/garage"
}

provider "garage" {
  endpoint = var.garage_endpoint
  token    = data.vault_kv_secret_v2.garage.data.admin_token
}
