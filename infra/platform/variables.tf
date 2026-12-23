variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Select dev or prod."
  }
}
variable "kube_context" {
  type = string
  validation {
    condition     = var.kube_context == "mts-spotify-${var.environment}"
    error_message = "Choose the EKS context of this environment."
  }
}
variable "monitoring_values" {
  type = string
  validation {
    condition     = var.monitoring_values == "monitoring-values-${var.environment}.yaml"
    error_message = "Choose the monitoring values of this environment."
  }
}
