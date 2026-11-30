terraform {
  required_version = ">= 1.10.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
  backend "s3" {}
}

provider "aws" {
  region              = local.aws.region
  allowed_account_ids = [local.aws.account]
}

// token comes from GITHUB_TOKEN (bootstrap.sh sets it)
provider "github" {
  owner = var.github_owner
}