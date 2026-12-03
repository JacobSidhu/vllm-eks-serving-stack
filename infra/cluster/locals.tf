data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  aws = {
    region  = "eu-west-2"
    account = var.account_id
  }

  name = "vllm-eks-serving-stack"

  // one base CIDR, every subnet gets cut from it. 2 AZs is the EKS minimum;
  // 4 subnets total (public + private per AZ)
  vpc_cidr = "10.0.0.0/16"
  azs      = slice(data.aws_availability_zones.available.names, 0, 2)

  // cidrsubnet(base, extra_bits, index): /16 + 4 bits = /20 subnets.
  // public get 0-1, private 8-9, leaves room to add more later.
  // keyed by AZ name so for_each addresses stay stable if the list ever grows
  network = {
    vpc_cidr = local.vpc_cidr
    azs      = local.azs
    public_subnets = {
      for i, az in local.azs : az => { az = az, cidr = cidrsubnet(local.vpc_cidr, 4, i) }
    }
    private_subnets = {
      for i, az in local.azs : az => { az = az, cidr = cidrsubnet(local.vpc_cidr, 4, i + 8) }
    }
  }

  // the state bucket and key aren't here on purpose: they come from
  // backend.hcl locally and TF_STATE_BUCKET / TF_STATE_KEY in CI
  project = {
    ecr_repo_name = "vllm-eks-serving-stack"
  }

  // named once so there's no bare 8000 scattered around
  ports = {
    https      = 443
    vllm       = 8000
    router     = 8080
    prometheus = 9090
    grafana    = 3000
  }
}