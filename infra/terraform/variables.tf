variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Choose dev or prod."
  }
}

variable "vpc_cidr" { type = string }
variable "zones" { type = list(string) }
variable "nodes_per_zone" { type = map(number) }
variable "node_type" { type = string }
variable "node_disk_gib" { type = number }

variable "postgres" {
  type = object({ instance_type = string, instances = number })
}

variable "redis" {
  type = object({ node_type = string, shards = number, replicas = number })
}

variable "search" {
  type = object({ node_type = string, nodes = number, disk_gib = number })
}

variable "kafka" {
  type = object({
    instance_type      = string
    brokers            = number
    disk_gib           = number
    replication_factor = number
    min_isr            = number
    retention_hours    = number
    partitions         = number
  })
}

variable "clickhouse" {
  type = object({ replicas = number, memory_gib = number })
}

variable "postgres_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "clickhouse_password" {
  type      = string
  sensitive = true
  ephemeral = true
}
