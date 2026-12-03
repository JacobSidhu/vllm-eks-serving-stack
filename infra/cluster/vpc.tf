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
