terraform {
  required_version = ">= 1.11.0"
  backend "s3" {}

  required_providers {
    aws        = { source = "hashicorp/aws", version = "6.28.0" }
    clickhouse = { source = "ClickHouse/clickhouse", version = "3.14.0" }
  }
}
