terraform {
  required_version = ">= 1.11"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.2"
    }
    restful = {
      source  = "magodo/restful"
      version = "~> 0.26.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.10"
    }
  }
}

locals {
  kubeconfig_path = coalesce(var.kubeconfig_path, "${path.module}/../../.kube/config")
}

provider "kubernetes" {
  config_path = local.kubeconfig_path
}

data "kubernetes_secret_v1" "provisioner" {
  metadata {
    name      = "stalwart-api-key"
    namespace = "mail"
  }
}

provider "restful" {
  base_url = var.stalwart_url
  security = {
    http = {
      token = {
        token = data.kubernetes_secret_v1.provisioner.data["token"]
      }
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
