locals {
  namespaces = toset(["mc-monitor", "mc-monitor-dev", "argocd", "monitoring"])
}

resource "kubernetes_namespace" "this" {
  for_each = local.namespaces
  metadata {
    name = each.value
  }
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = kubernetes_namespace.this["argocd"].metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_chart_version
  timeout    = 900

  values = [yamlencode({
    configs = {
      params = { "server.insecure" = true } # port-forward mögé, TLS a klaszteren kívül
    }
  })]

  depends_on = [kubernetes_namespace.this]
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus-stack"
  namespace  = kubernetes_namespace.this["monitoring"].metadata[0].name
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = var.kube_prometheus_chart_version
  timeout    = 1200

  values = [yamlencode({
    grafana = {
      sidecar = { dashboards = { enabled = true, searchNamespace = "ALL" } }
    }
    prometheus = {
      prometheusSpec = {
        retention                               = "6h"
        serviceMonitorSelectorNilUsesHelmValues = false
        ruleSelectorNilUsesHelmValues           = false
      }
    }
  })]

  depends_on = [kubernetes_namespace.this]
}

# Only needed for a private repository: Argo CD repository credential.
resource "kubernetes_secret_v1" "argocd_repo" {
  count = var.git_token == "" ? 0 : 1

  metadata {
    name      = "repo-mc-monitor"
    namespace = kubernetes_namespace.this["argocd"].metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  data = {
    type     = "git"
    url      = var.git_repo_url
    username = var.git_username
    password = var.git_token
  }

  depends_on = [helm_release.argocd]
}

# kubectl provider: the Application CRD only exists after the argo-cd Helm release,
# which makes kubernetes_manifest fail at plan time.
# One Application per environment; both point at overlays of the same base.
resource "kubectl_manifest" "argocd_application" {
  yaml_body = templatefile("${path.module}/argocd-application.yaml", {
    name      = "mc-monitor"
    path      = "deploy/overlays/prod"
    namespace = "mc-monitor"
    repo_url  = var.git_repo_url
    revision  = var.git_target_revision
  })

  wait_for_rollout = false

  depends_on = [
    helm_release.argocd,
    helm_release.kube_prometheus_stack,
    kubernetes_secret_v1.argocd_repo,
  ]
}

resource "kubectl_manifest" "argocd_application_dev" {
  yaml_body = templatefile("${path.module}/argocd-application.yaml", {
    name      = "mc-monitor-dev"
    path      = "deploy/overlays/dev"
    namespace = "mc-monitor-dev"
    repo_url  = var.git_repo_url
    revision  = var.git_target_revision
  })

  wait_for_rollout = false

  depends_on = [
    helm_release.argocd,
    helm_release.kube_prometheus_stack,
    kubernetes_secret_v1.argocd_repo,
  ]
}

output "argocd_port_forward" {
  value = "kubectl -n argocd port-forward svc/argocd-server 8080:80"
}

output "grafana_port_forward" {
  value = "kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80"
}
