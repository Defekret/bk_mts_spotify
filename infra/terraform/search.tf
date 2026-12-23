resource "aws_opensearch_domain" "catalog" {
  domain_name    = "${local.name}-catalog"
  engine_version = "OpenSearch_2.17"
  cluster_config {
    instance_type            = var.search.node_type
    instance_count           = var.search.nodes
    dedicated_master_enabled = local.prod
    dedicated_master_type    = local.prod ? "m6g.large.search" : null
    dedicated_master_count   = local.prod ? 3 : null
    zone_awareness_enabled   = local.prod
    dynamic "zone_awareness_config" {
      for_each = local.prod ? [3] : []
      content { availability_zone_count = zone_awareness_config.value }
    }
  }
  vpc_options {
    subnet_ids         = local.prod ? local.subnet_ids[local.primary] : slice(local.subnet_ids[local.primary], 0, 1)
    security_group_ids = [aws_security_group.database["search"].id]
  }
  ebs_options {
    ebs_enabled = true
    volume_type = "gp3"
    volume_size = var.search.disk_gib
  }
  encrypt_at_rest { enabled = true }
  node_to_node_encryption { enabled = true }
  domain_endpoint_options {
    enforce_https       = true
    tls_security_policy = "Policy-Min-TLS-1-2-2019-07"
  }
}

resource "clickhouse_service" "analytics" {
  name                  = local.name
  cloud_provider        = "aws"
  region                = local.primary
  num_replicas          = var.clickhouse.replicas
  min_replica_memory_gb = var.clickhouse.memory_gib
  max_replica_memory_gb = var.clickhouse.memory_gib
  idle_scaling          = !local.prod
  idle_timeout_minutes  = local.prod ? null : 15
  ip_access = [for zone, address in aws_eip.nat : {
    source      = "${address.public_ip}/32"
    description = "${local.name}-${zone}"
  }]
  password_wo         = var.clickhouse_password
  password_wo_version = 1
}
