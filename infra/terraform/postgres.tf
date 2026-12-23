resource "aws_db_subnet_group" "postgres" {
  for_each   = local.networks
  region     = each.key
  name       = local.name
  subnet_ids = local.subnet_ids[each.key]
}

resource "aws_rds_cluster_parameter_group" "primary" {
  name   = "${local.name}-pg16"
  family = "aurora-postgresql16"
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
  dynamic "parameter" {
    for_each = local.prod ? ["60"] : []
    content {
      name  = "rds.global_db_rpo"
      value = parameter.value
    }
  }
}

resource "aws_rds_global_cluster" "postgres" {
  count                     = local.prod ? 1 : 0
  global_cluster_identifier = local.name
  engine                    = "aurora-postgresql"
  engine_version            = "16.11"
  storage_encrypted         = true
}

resource "aws_rds_cluster" "primary" {
  cluster_identifier                  = local.name
  engine                              = "aurora-postgresql"
  engine_version                      = "16.11"
  global_cluster_identifier           = local.prod ? aws_rds_global_cluster.postgres[0].id : null
  db_cluster_parameter_group_name     = aws_rds_cluster_parameter_group.primary.name
  db_subnet_group_name                = aws_db_subnet_group.postgres[local.primary].name
  vpc_security_group_ids              = [aws_security_group.database["postgres"].id]
  master_username                     = "musicadmin"
  master_password_wo                  = var.postgres_password
  master_password_wo_version          = 1
  iam_database_authentication_enabled = true
  storage_encrypted                   = true
  backup_retention_period             = local.prod ? 35 : 1
  deletion_protection                 = local.prod
  skip_final_snapshot                 = !local.prod
  final_snapshot_identifier           = local.prod ? "${local.name}-final" : null
}

resource "aws_rds_cluster_instance" "primary" {
  count               = var.postgres.instances
  identifier          = "${local.name}-${count.index}"
  cluster_identifier  = aws_rds_cluster.primary.id
  availability_zone   = var.zones[count.index]
  engine              = aws_rds_cluster.primary.engine
  engine_version      = aws_rds_cluster.primary.engine_version
  instance_class      = var.postgres.instance_type
  publicly_accessible = false
}

resource "aws_kms_key" "recovery" {
  count               = local.prod ? 1 : 0
  region              = local.recovery
  description         = "Aurora ${local.name} recovery"
  enable_key_rotation = true
}

resource "aws_security_group" "recovery" {
  count  = local.prod ? 1 : 0
  region = local.recovery
  name   = "${local.name}-postgres"
  vpc_id = aws_vpc.music[local.recovery].id
  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_rds_cluster" "recovery" {
  count                               = local.prod ? 1 : 0
  region                              = local.recovery
  cluster_identifier                  = "${local.name}-recovery"
  engine                              = aws_rds_cluster.primary.engine
  engine_version                      = aws_rds_cluster.primary.engine_version
  global_cluster_identifier           = aws_rds_global_cluster.postgres[0].id
  db_subnet_group_name                = aws_db_subnet_group.postgres[local.recovery].name
  vpc_security_group_ids              = [aws_security_group.recovery[0].id]
  storage_encrypted                   = true
  iam_database_authentication_enabled = true
  kms_key_id                          = aws_kms_key.recovery[0].arn
  source_region                       = local.primary
  deletion_protection                 = true
  skip_final_snapshot                 = true
  depends_on                          = [aws_rds_cluster_instance.primary]
}

resource "aws_rds_cluster_instance" "recovery" {
  count               = local.prod ? 1 : 0
  region              = local.recovery
  identifier          = "${local.name}-recovery"
  cluster_identifier  = aws_rds_cluster.recovery[0].id
  engine              = aws_rds_cluster.primary.engine
  engine_version      = aws_rds_cluster.primary.engine_version
  instance_class      = var.postgres.instance_type
  publicly_accessible = false
}
