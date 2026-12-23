output "cluster_name" { value = aws_eks_cluster.music.name }

output "postgres_writer" { value = aws_rds_cluster.primary.endpoint }

output "postgres_readers" { value = aws_rds_cluster.primary.reader_endpoint }

output "redis" {
  value = local.prod ? aws_elasticache_replication_group.redis.configuration_endpoint_address : aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "search" { value = aws_opensearch_domain.catalog.endpoint }

output "buckets" {
  value = { for name, bucket in aws_s3_bucket.store : name => bucket.id }
}

output "kafka_iam" {
  value = { for region, cluster in aws_msk_cluster.events : region => cluster.bootstrap_brokers_sasl_iam }
}

output "clickhouse_service_id" { value = clickhouse_service.analytics.id }
