locals {
  istio_version    = "1.31.3"
  istio_repository = "https://istio-release.storage.googleapis.com/charts"
  kubeconfig       = pathexpand("~/.kube/config")
}

provider "helm" {
  kubernetes {
    config_path    = local.kubeconfig
    config_context = var.kube_context
  }
}

provider "kubernetes" {
  config_path    = local.kubeconfig
  config_context = var.kube_context
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  repository       = local.istio_repository
  chart            = "base"
  version          = local.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
}

resource "helm_release" "istiod" {
  name       = "istiod"
  repository = local.istio_repository
  chart      = "istiod"
  version    = local.istio_version
  namespace  = "istio-system"
  wait       = true
  values     = [file("${path.module}/istiod-values-${var.environment}.yaml")]
  depends_on = [helm_release.istio_base]
}

resource "helm_release" "ingress_gateway" {
  name       = "istio-ingress"
  repository = local.istio_repository
  chart      = "gateway"
  version    = local.istio_version
  namespace  = "istio-system"
  wait       = true
  timeout    = 900
  values     = [file("${path.module}/gateway-values-${var.environment}.yaml")]
  depends_on = [helm_release.istiod]
}

resource "kubernetes_storage_class_v1" "metrics" {
  metadata {
    name = "music-gp3"
  }
  storage_provisioner    = "ebs.csi.aws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  reclaim_policy         = "Retain"
  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
}

resource "helm_release" "monitoring" {
  name             = "kube-prometheus-stack"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "67.7.0"
  namespace        = "monitoring"
  create_namespace = true
  wait             = true
  timeout          = 600
  values           = [file("${path.module}/${var.monitoring_values}")]
  depends_on       = [kubernetes_storage_class_v1.metrics]
}
