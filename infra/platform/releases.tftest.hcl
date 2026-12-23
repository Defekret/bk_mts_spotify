mock_provider "helm" {}
mock_provider "kubernetes" {}

run "check_releases" {
  command = plan

  assert {
    condition = (
      var.kube_context == "mts-spotify-${var.environment}" &&
      var.monitoring_values == "monitoring-values-${var.environment}.yaml" &&
      yamldecode(helm_release.ingress_gateway.values[0]).labels.istio == "ingress" &&
      yamldecode(helm_release.ingress_gateway.values[0]).service.type == "LoadBalancer"
    )
    error_message = "Check cluster context, values and Istio ingress."
  }

  assert {
    condition = (
      yamldecode(helm_release.monitoring.values[0]).prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.storageClassName ==
      kubernetes_storage_class_v1.metrics.metadata[0].name
    )
    error_message = "Prometheus PVC should use the EBS storage class."
  }
}
