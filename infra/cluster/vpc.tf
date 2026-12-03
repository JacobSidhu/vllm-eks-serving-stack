// network for the cluster. only the VPC itself so far - subnets, internet
// gateway, NAT and route tables come next. the address plan (CIDR, AZs,
// subnet ranges) lives in locals.tf so it's decided in one place.

resource "aws_vpc" "main" {
  cidr_block = local.network.vpc_cidr // 10.0.0.0/16

  // both needed for EKS: nodes have to resolve the cluster endpoint and other
  // AWS service names, and private endpoints only work with DNS hostnames on
  enable_dns_support   = true
  enable_dns_hostnames = true

  // Project tag comes from default_tags in terraform.tf
  tags = {
    Name = "${local.name}-vpc"
  }
}

// Subnets are created in locals.tf, so we can use a for_each to create them all
resource "aws_subnet" "public" {
  for_each = local.network.public_subnets

  vpc_id                  = aws_vpc.main.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = true

  tags = {
    Name = "${local.name}-public-${each.key}"
  }
}

resource "aws_subnet" "private" {
  for_each = local.network.private_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = {
    Name = "${local.name}-private-${each.key}"
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name}-igw"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}