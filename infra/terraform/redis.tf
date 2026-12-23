resource "aws_elasticache_subnet_group" "redis" {
  name       = local.name
  subnet_ids = local.subnet_ids[local.primary]
}

resource "aws_elasticache_user" "default" {
  user_id              = "${local.name}-disabled"
  user_name            = "default"
  engine               = "redis"
  access_string        = "off ~* -@all"
  no_password_required = true
}

resource "aws_elasticache_user" "client" {
  user_id       = "${local.name}-client"
  user_name     = "${local.name}-client"
  engine        = "redis"
  access_string = "on ~* +@read +@write +@scripting +ping +cluster|slots -flushall -flushdb"
  authentication_mode { type = "iam" }
}

resource "aws_elasticache_user_group" "music" {
  user_group_id = local.name
  engine        = "redis"
  user_ids      = [aws_elasticache_user.default.user_id, aws_elasticache_user.client.user_id]
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = local.name
  description                = "Session and discovery cache"
  subnet_group_name          = aws_elasticache_subnet_group.redis.name
  security_group_ids         = [aws_security_group.database["redis"].id]
  user_group_ids             = [aws_elasticache_user_group.music.user_group_id]
  engine                     = "redis"
  engine_version             = "7.1"
  parameter_group_name       = local.prod ? "default.redis7.cluster.on" : "default.redis7"
  node_type                  = var.redis.node_type
  num_node_groups            = local.prod ? var.redis.shards : null
  replicas_per_node_group    = local.prod ? var.redis.replicas : null
  num_cache_clusters         = local.prod ? null : var.redis.shards * (1 + var.redis.replicas)
  automatic_failover_enabled = local.prod
  multi_az_enabled           = local.prod
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
}
