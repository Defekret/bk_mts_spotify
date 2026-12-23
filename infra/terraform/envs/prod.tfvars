environment    = "prod"
vpc_cidr       = "10.32.0.0/16"
zones          = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
nodes_per_zone = { eu-central-1a = 13, eu-central-1b = 13, eu-central-1c = 13 }
node_type      = "m7i.8xlarge"
node_disk_gib  = 100

postgres = { instance_type = "db.r7g.8xlarge", instances = 3 }
redis    = { node_type = "cache.r7g.4xlarge", shards = 16, replicas = 2 }
search   = { node_type = "r6g.2xlarge.search", nodes = 9, disk_gib = 1024 }
kafka = {
  instance_type      = "kafka.m7g.xlarge"
  brokers            = 6
  disk_gib           = 8192
  replication_factor = 3
  min_isr            = 2
  retention_hours    = 168
  partitions         = 48
}
clickhouse = { replicas = 3, memory_gib = 64 }
