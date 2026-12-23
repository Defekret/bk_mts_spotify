provider "aws" {
  region = "eu-central-1"
  default_tags {
    tags = { Project = "mts-spotify", Environment = var.environment }
  }
}

provider "clickhouse" {}

locals {
  name = "mts-spotify-${var.environment}"
  prod = var.environment == "prod"
}
