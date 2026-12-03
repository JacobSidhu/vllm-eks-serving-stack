// EKS control plane. no node groups yet.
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

  // AWS-0039 (no KMS envelope encryption for Secrets) is still open: either
  // add a KMS key (runner has the KMS policy for it) or accept. not decided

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
