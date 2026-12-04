// network for the cluster: VPC, 2 public + 2 private subnets, internet
// gateway, one NAT gateway, and public + private routing. the address plan
// (CIDR, AZs, subnet ranges) lives in locals.tf so it's decided in one place.
// Project tag on everything comes from default_tags in terraform.tf; the
// runner's EC2 permissions (bootstrap) depend on it.

resource "aws_vpc" "main" {
  cidr_block = local.network.vpc_cidr // 10.0.0.0/16

  // both needed for EKS: nodes have to resolve the cluster endpoint and other
  // AWS service names, and private endpoints only work with DNS hostnames on
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.name}-vpc"
  }
}

// -----------------------------------------------------------------------------
// Subnets
// -----------------------------------------------------------------------------
// one public + one private per AZ (2 AZs = EKS minimum). CIDRs and AZs come
// from the maps in locals.tf, keyed by AZ name, so addresses look like
// aws_subnet.private["eu-west-2a"] and don't shift if an AZ is added.

// load balancers and the NAT gateway live here
resource "aws_subnet" "public" {
  for_each = local.network.public_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az
  // nothing is meant to launch instances here (NAT and LBs bring their own
  // addresses), so this may be dropped later
  map_public_ip_on_launch = true

  tags = {
    Name                     = "${local.name}-public-${each.key}"
    "kubernetes.io/role/elb" = "1"
  }
}

// nodes and pods live here. /20 each because the VPC CNI gives every pod a
// VPC IP. no public IPs
resource "aws_subnet" "private" {
  for_each = local.network.private_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = {
    Name                              = "${local.name}-private-${each.key}"
    "kubernetes.io/role/internal-elb" = "1"
  }
}

// -----------------------------------------------------------------------------
// Public routing
// -----------------------------------------------------------------------------

// the VPC's way in/out of the internet, for the public subnets
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name}-igw"
  }
}

// one table for both public subnets - they all route the same way.
// everything not inside the VPC goes to the internet gateway.
// no Name tag yet, only Project from default_tags
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = {
    Name = "${local.name}-public-rt"
  }
}

// attach each public subnet to that table, keyed by AZ like the subnets
resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

// -----------------------------------------------------------------------------
// NAT (outbound internet for the private subnets)
// -----------------------------------------------------------------------------
// one NAT gateway, not one per AZ: a NAT costs per hour + per GB, and this is
// a dev cluster that gets destroyed often. trade-off: if the first AZ goes
// down, private subnets in the other AZ lose outbound internet too (image
// pulls, model downloads), and their traffic crosses AZs (cross-AZ charges).
// switch to one per AZ (for_each over public subnets) if that matters.
//
// used by the private route table below.

// fixed public IP for the NAT gateway. also the source address any outside
// service sees for traffic from the nodes
resource "aws_eip" "nat" {
  domain = "vpc"
  tags = {
    Name = "${local.name}-nat-eip"
  }
}

// lives in the first AZ's public subnet so it can reach the internet gateway
resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[local.network.azs[0]].id

  tags = {
    Name = "${local.name}-nat"
  }
  depends_on = [aws_internet_gateway.main] // NAT needs the IGW to exist first
}

// -----------------------------------------------------------------------------
// Private routing
// -----------------------------------------------------------------------------
// one table for both private subnets (one NAT, so they route the same way).
// everything not inside the VPC goes out through the NAT gateway.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${local.name}-private-rt"
  }
}

// attach each private subnet to that table, keyed by AZ like the subnets
resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}
