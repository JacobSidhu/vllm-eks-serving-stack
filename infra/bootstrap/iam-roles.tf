// github's oidc provider already exists in the account (only one per url, and
// other projects use it) so just look it up. destroying this stack won't touch it
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

// trust = who can assume it, attached policies = what it can do.
// short sessions, and tagged so it's easy to find in access reviews
resource "aws_iam_role" "cluster_runner" {
  name                 = local.cluster_runner.role_name
  description          = local.cluster_runner.description
  assume_role_policy   = data.aws_iam_policy_document.cluster_runner_trust.json
  max_session_duration = local.cluster_runner.max_session_duration
  tags                 = local.cluster_runner.tags
}

// -----------------------------------------------------------------------------
// EKS cluster admin (human access to the Kubernetes API)
// -----------------------------------------------------------------------------
// user -> assumes role (MFA required) -> role is mapped to cluster-admin by an
// EKS access entry in the cluster stack. the user itself can do nothing else.
// access keys for the user are made by hand (aws iam create-access-key), not
// here, so they never land in terraform state

resource "aws_iam_user" "eks_cluster_admin" {
  name = local.eks_cluster_admin.name
  tags = local.eks_cluster_admin.tags
}

// trust: eks_cluster_admin_trust. permissions: eks_cluster_admin_describe
// (just enough for `aws eks update-kubeconfig`). Kubernetes RBAC comes from
// the access entry, not from IAM
resource "aws_iam_role" "eks_cluster_admin_role" {
  name                 = local.eks_cluster_admin.role_name
  description          = local.eks_cluster_admin.description
  assume_role_policy   = data.aws_iam_policy_document.eks_cluster_admin_trust.json
  max_session_duration = local.eks_cluster_admin.max_session_duration
  tags                 = local.eks_cluster_admin.tags
}
