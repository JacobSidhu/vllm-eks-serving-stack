locals {

  aws = {
    region  = "eu-west-2"
    account = var.account_id
  }

  project = {
    name                        = "vllm-eks-serving-stack"
    description                 = "vLLM model replicas on Amazon EKS behind a session-aware router, built with Terraform, monitored with Prometheus + Grafana, and load-tested on CPU vs GPU."
    bootstrap_state_bucket_name = var.bucket_name
    cluster_state_bucket_name   = var.bucket_name
    // one place for the cluster state path: the S3 policy and the github
    // variable both use it, so they can't drift apart
    cluster_state_key = "projects/vllm-eks-serving-stack/terraform/state/main/terraform.tfstate"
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

  // the human way into the Kubernetes API: an IAM user that can only assume
  // one role, and that role gets cluster-admin through an EKS access entry
  // (created by the cluster stack). names start with the project prefix, so
  // they fall inside the runner's role/policy scope - see SECURITY.md
  eks_cluster_admin = {
    name                 = "${local.project.name}-eks-cluster-admin"
    role_name            = "${local.project.name}-eks-cluster-admin-role"
    description          = "Human admin access to the EKS cluster API, assumed by the eks-cluster-admin user with MFA"
    max_session_duration = 3600
    tags = {
      Project = local.project.name
      purpose = "eks-cluster-admin"
    }
  }

  // github environment that's allowed to assume the runner role.
  // used by both the trust policy and github.tf so they can't drift apart
  github = {
    environment = "${local.project.name}-cluster"
    branch      = "main"
  }

}