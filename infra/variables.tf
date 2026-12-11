variable "cluster_name" {
  description = "k3d cluster name; the kubeconfig context is k3d-<name>."
  type        = string
  default     = "mc-monitor"
}

variable "kubeconfig" {
  description = "Path of the kubeconfig written by k3d."
  type        = string
  default     = "~/.kube/config"
}

variable "git_repo_url" {
  description = "Public GitHub repository that Argo CD watches."
  type        = string
  default     = "https://github.com/change-me/mc-monitor.git" # ELLENŐRIZD: saját repó
}

variable "git_target_revision" {
  description = "Branch Argo CD tracks."
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "argo-cd Helm chart version."
  type        = string
  default     = "7.7.11" # ELLENŐRIZD: helm search repo argo-cd --versions
}

variable "kube_prometheus_chart_version" {
  description = "kube-prometheus-stack Helm chart version."
  type        = string
  default     = "65.5.1" # ELLENŐRIZD: helm search repo kube-prometheus-stack --versions
}
