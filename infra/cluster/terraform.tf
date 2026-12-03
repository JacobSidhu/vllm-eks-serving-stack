terraform {
  required_version = ">= 1.10.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  backend "s3" {}
}

provider "aws" {
  region              = local.aws.region
  allowed_account_ids = [local.aws.account]

  default_tags {
    tags = { Project = local.name }
  }
}