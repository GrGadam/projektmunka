terraform {
  required_version = ">= 1.6"
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17" # ELLENŐRIZD: helm provider 3.x új provider blokk szintaxist használ
    }
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 2.1"
    }
  }
}

provider "kubernetes" {
  config_path    = pathexpand(var.kubeconfig)
  config_context = "k3d-${var.cluster_name}"
}

provider "helm" {
  kubernetes {
    config_path    = pathexpand(var.kubeconfig)
    config_context = "k3d-${var.cluster_name}"
  }
}

provider "kubectl" {
  config_path    = pathexpand(var.kubeconfig)
  config_context = "k3d-${var.cluster_name}"
}
