resource "aws_msk_configuration" "events" {
  for_each          = local.networks
  region            = each.key
  name              = "${local.name}-events"
  kafka_versions    = ["3.9.x"]
  server_properties = <<-CONFIG
    auto.create.topics.enable=false
    num.partitions=${var.kafka.partitions}
    default.replication.factor=${var.kafka.replication_factor}
    min.insync.replicas=${var.kafka.min_isr}
    log.retention.hours=${var.kafka.retention_hours}
    unclean.leader.election.enable=false
  CONFIG
}

resource "aws_msk_cluster" "events" {
  for_each               = local.networks
  region                 = each.key
  cluster_name           = local.name
  kafka_version          = "3.9.x"
  number_of_broker_nodes = var.kafka.brokers
  broker_node_group_info {
    instance_type   = var.kafka.instance_type
    client_subnets  = local.subnet_ids[each.key]
    security_groups = [aws_security_group.kafka[each.key].id]
    storage_info {
      ebs_storage_info {
        volume_size = var.kafka.disk_gib
      }
    }
  }
  client_authentication {
    sasl { iam = true }
  }
  encryption_info {
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }
  configuration_info {
    arn      = aws_msk_configuration.events[each.key].arn
    revision = aws_msk_configuration.events[each.key].latest_revision
  }
}
