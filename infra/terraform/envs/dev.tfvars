environment    = "dev"
vpc_cidr       = "10.33.0.0/16"
zones          = ["eu-central-1a", "eu-central-1b"]
nodes_per_zone = { eu-central-1a = 1, eu-central-1b = 1 }
node_type      = "m7i.xlarge"
node_disk_gib  = 50

postgres = { instance_type = "db.t4g.medium", instances = 1 }
redis    = { node_type = "cache.t3.micro", shards = 1, replicas = 0 }
search   = { node_type = "t3.small.search", nodes = 1, disk_gib = 10 }
kafka = {
  instance_type      = "kafka.t3.small"
  brokers            = 2
  disk_gib           = 10
  replication_factor = 2
  min_isr            = 1
  retention_hours    = 24
  partitions         = 3
}
clickhouse = { replicas = 2, memory_gib = 8 }
