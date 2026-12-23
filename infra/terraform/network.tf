locals {
  primary  = "eu-central-1"
  recovery = "eu-west-1"
  networks = merge({
    (local.primary) = { cidr = var.vpc_cidr, zones = var.zones }
    }, local.prod ? {
    (local.recovery) = { cidr = "10.34.0.0/16", zones = ["eu-west-1a", "eu-west-1b", "eu-west-1c"] }
  } : {})
  private_subnets = merge([
    for region, network in local.networks : {
      for idx, zone in network.zones : zone => {
        region = region
        cidr   = cidrsubnet(network.cidr, 3, idx)
      }
    }
  ]...)
  subnet_ids = {
    for region, network in local.networks : region => [
      for zone in network.zones : aws_subnet.private[zone].id
    ]
  }
}

resource "aws_vpc" "music" {
  for_each             = local.networks
  region               = each.key
  cidr_block           = each.value.cidr
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "${local.name}-${each.key}" }
}

resource "aws_subnet" "private" {
  for_each          = local.private_subnets
  region            = each.value.region
  availability_zone = each.key
  vpc_id            = aws_vpc.music[each.value.region].id
  cidr_block        = each.value.cidr
  tags = each.value.region == local.primary ? {
    "kubernetes.io/role/internal-elb"     = "1"
    "kubernetes.io/cluster/${local.name}" = "shared"
  } : {}
}

resource "aws_internet_gateway" "primary" {
  vpc_id = aws_vpc.music[local.primary].id
}

resource "aws_subnet" "public" {
  for_each          = var.nodes_per_zone
  availability_zone = each.key
  vpc_id            = aws_vpc.music[local.primary].id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 224 + index(var.zones, each.key))
  tags = {
    "kubernetes.io/role/elb"              = "1"
    "kubernetes.io/cluster/${local.name}" = "shared"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.music[local.primary].id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.primary.id
  }
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_eip" "nat" {
  for_each = var.nodes_per_zone
  domain   = "vpc"
}

resource "aws_nat_gateway" "zonal" {
  for_each      = var.nodes_per_zone
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id
  depends_on    = [aws_internet_gateway.primary]
}

resource "aws_route_table" "private" {
  for_each = local.private_subnets
  region   = each.value.region
  vpc_id   = aws_vpc.music[each.value.region].id
}

resource "aws_route_table_association" "private" {
  for_each       = local.private_subnets
  region         = each.value.region
  subnet_id      = aws_subnet.private[each.key].id
  route_table_id = aws_route_table.private[each.key].id
}

resource "aws_route" "outbound" {
  for_each               = toset(var.zones)
  route_table_id         = aws_route_table.private[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.zonal[each.key].id
}

resource "aws_vpc_peering_connection" "events" {
  count       = local.prod ? 1 : 0
  vpc_id      = aws_vpc.music[local.primary].id
  peer_vpc_id = aws_vpc.music[local.recovery].id
  peer_region = local.recovery
}

resource "aws_vpc_peering_connection_accepter" "events" {
  count                     = local.prod ? 1 : 0
  region                    = local.recovery
  vpc_peering_connection_id = aws_vpc_peering_connection.events[0].id
  auto_accept               = true
}

resource "aws_route" "peering" {
  for_each                  = local.prod ? local.private_subnets : {}
  region                    = each.value.region
  route_table_id            = aws_route_table.private[each.key].id
  destination_cidr_block    = local.networks[each.value.region == local.primary ? local.recovery : local.primary].cidr
  vpc_peering_connection_id = aws_vpc_peering_connection_accepter.events[0].id
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id          = aws_vpc.music[local.primary].id
  service_name    = "com.amazonaws.${local.primary}.s3"
  route_table_ids = [for zone in var.zones : aws_route_table.private[zone].id]
}

resource "aws_security_group" "database" {
  for_each = { postgres = 5432, redis = 6379, search = 443 }
  name     = "${local.name}-${each.key}"
  vpc_id   = aws_vpc.music[local.primary].id
  ingress {
    from_port       = each.value
    to_port         = each.value
    protocol        = "tcp"
    security_groups = [aws_eks_cluster.music.vpc_config[0].cluster_security_group_id]
  }
}

resource "aws_security_group" "kafka" {
  for_each = local.networks
  region   = each.key
  name     = "${local.name}-kafka"
  vpc_id   = aws_vpc.music[each.key].id
  ingress {
    from_port   = 9098
    to_port     = 9098
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
  ingress {
    from_port = 0
    to_port   = 0
    protocol  = "-1"
    self      = true
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
