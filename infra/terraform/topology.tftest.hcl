mock_provider "aws" {}
mock_provider "clickhouse" {}

run "check_topology" {
  command = plan

  variables {
    postgres_password   = "mock-only"
    clickhouse_password = "mock-only"
  }

  assert {
    condition = (
      length(aws_eks_node_group.apps) == (var.environment == "prod" ? 3 : 2) &&
      alltrue([for zone, group in aws_eks_node_group.apps :
        contains(var.zones, zone) &&
        group.scaling_config[0].desired_size == (var.environment == "prod" ? 13 : 1) &&
        group.instance_types[0] == (var.environment == "prod" ? "m7i.8xlarge" : "m7i.xlarge")
      ])
    )
    error_message = "EKS node types and per-zone counts must match NODES."
  }

  assert {
    condition = alltrue([for region, cluster in aws_msk_cluster.events :
      cluster.number_of_broker_nodes % length(local.subnet_ids[region]) == 0
    ])
    error_message = "MSK brokers must be distributed evenly across availability zones."
  }

  assert {
    condition = var.environment == "dev" || (
      length(aws_msk_cluster.events) == 2 &&
      length(aws_s3_bucket.store) == 3 &&
      length(aws_rds_cluster_instance.primary) == 3 &&
      length(aws_rds_cluster_instance.recovery) == 1
    )
    error_message = "Production needs both regions for the journal, media and PostgreSQL."
  }
}
