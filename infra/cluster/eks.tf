// EKS control plane, its log group, and admin access for the bootstrap admin
// role. node group in node-group.tf, KMS key in kms.tf.
//
// cluster name has to be exactly local.name: the runner's EKS policy
// (bootstrap) only matches cluster/vllm-eks-serving-stack and things under it.

// EKS writes control-plane logs to this exact name. creating it here first
// means terraform owns the retention (otherwise EKS creates it with
// never-expire). the runner's logs policy only covers /aws/eks/<name>/*
resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/aws/eks/${local.name}/cluster"
  retention_in_days = 7 // dev cluster, destroyed often. logs are cheap to lose
}

resource "aws_eks_cluster" "this" {
  name     = local.name
  role_arn = aws_iam_role.cluster.arn

  // all five control-plane log types (Trivy AWS-0038). audit is the
  // noisy/expensive one; short retention above keeps that bounded
  enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  vpc_config {
    // both subnet tiers: EKS puts its control-plane ENIs in these, and load
    // balancers need the public ones
    subnet_ids = concat(
      values(aws_subnet.public)[*].id,
      values(aws_subnet.private)[*].id,
    )

    // nodes (private subnets) talk to the API over the private endpoint
    endpoint_private_access = true

    // public endpoint stays on so I can run kubectl from my laptop, but only
    // from admin_cidr (a single /32, enforced in variables.tf).
    // Trivy still reports both of these whatever the CIDR is:
    //   AWS-0040 - any public endpoint at all
    //   AWS-0041 - any non-private CIDR, even one /32
    // accepted, not fixed: see SECURITY.md. the API still needs IAM auth +
    // an access entry on top of the IP check. revisit once there's a
    // VPN/bastion or an in-VPC CI runner and the public endpoint can go.
    // GitHub-hosted runners are NOT in admin_cidr, so CI can manage the
    // cluster through the AWS API but can't reach the Kubernetes API
    #trivy:ignore:AWS-0040
    endpoint_public_access = true
    #trivy:ignore:AWS-0041
    public_access_cidrs = [var.admin_cidr]
  }

  // envelope-encrypt Kubernetes Secrets with our own KMS key (kms.tf), fixes
  // Trivy AWS-0039. can be added to a cluster later but never removed
  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = aws_kms_key.kms.arn
    }
  }

  // access entries only (no aws-auth ConfigMap). the creator (the CI runner)
  // does NOT get cluster-admin; only the admin role below does. both settings
  // are effectively create-time: changing them later replaces the cluster or
  // has to go step by step (CONFIG_MAP -> API_AND_CONFIG_MAP -> API)
  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }

  tags = {
    Name = local.name
  }

  // the role needs its policy before EKS uses it, and must keep it until the
  // cluster is gone (otherwise destroy can hang/leave ENIs behind). log group
  // first so EKS doesn't create its own
  depends_on = [
    aws_iam_role_policy_attachment.cluster,
    aws_cloudwatch_log_group.cluster,
  ]
}

// the human admin role from bootstrap (EKS_ADMIN_ROLE_ARN -> TF_VAR). the
// entry lets the role authenticate; the association gives it cluster-admin.
// kubectl still only works from admin_cidr (public endpoint)
resource "aws_eks_access_entry" "this" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = var.eks_cluster_admin_role_arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admin" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = var.eks_cluster_admin_role_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope { type = "cluster" }
  depends_on = [aws_eks_access_entry.this]
}