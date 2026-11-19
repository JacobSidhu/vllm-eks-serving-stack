// iam-policies.tf
//
// Creates managed IAM policies from the documents in iam-policy-document.tf.
// Each policy gets the runner role's name followed by its map key, so the
// permissions are easy to identify in AWS.
//
// Each managed policy is attached to the same runner role. This attachment
// resource owns the complete list of identities attached to each policy, so
// these policies are dedicated to the runner. List any additional intended
// identities here before sharing them elsewhere.
//
// Iterate over the policy resources directly so new policy documents cannot
// be accidentally left out of a second, manually maintained attachment map.
resource "aws_iam_policy_attachment" "cluster_runner" {
  for_each = aws_iam_policy.cluster_runner
  name     = "${local.cluster_runner.role_name}-${each.key}"
  // Each value above supplies the policy ARN for this attachment.
  roles      = [aws_iam_role.cluster_runner.name]
  policy_arn = each.value.arn
}

// Turn each policy document into a separate AWS managed policy.
// The keys identify policy instances, such as cluster_runner["network"].
// eks_node uses the eks_role document for the IAM roles used by EKS.
resource "aws_iam_policy" "cluster_runner" {
  for_each = {
    s3             = data.aws_iam_policy_document.s3.json
    network        = data.aws_iam_policy_document.network.json
    security_group = data.aws_iam_policy_document.security_group.json
    node           = data.aws_iam_policy_document.node.json
    ecr            = data.aws_iam_policy_document.ecr.json
    eks            = data.aws_iam_policy_document.eks.json
    eks_node       = data.aws_iam_policy_document.eks_role.json
    kms            = data.aws_iam_policy_document.kms.json
    logs           = data.aws_iam_policy_document.logs.json
  }
  name = "${local.cluster_runner.role_name}-${each.key}"
  // Each document supplies the JSON permissions; this resource creates the policy.
  policy = each.value
}
