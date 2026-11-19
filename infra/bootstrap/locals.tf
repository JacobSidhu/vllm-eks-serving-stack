data "aws_caller_identity" "current" {}

locals {

  aws = {
    region  = "eu-west-2"
    account = data.aws_caller_identity.current.account_id
  }

  project = {
    name                        = "vllm-eks-serving-stack"
    description                 = "vLLM model replicas on Amazon EKS behind a session-aware router, built with Terraform, monitored with Prometheus + Grafana, and load-tested on CPU vs GPU."
    bootstrap_state_bucket_name = var.bucket_name
    cluster_state_bucket_name   = var.bucket_name
  }

  cluster_runner = {
    role_name            = "${local.project.name}-cluster-runner"
    policy_name          = "${local.project.name}-cluster-runner"
    description          = "This role is used to run main cluster infrastructure"
    max_session_duration = 3600
    tags = {
      Project = local.project.name
      purpose = "terraform-cluster-runner"
    }

  }

}