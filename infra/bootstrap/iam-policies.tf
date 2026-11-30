// attach every policy below to the runner role.
// aws_iam_policy_attachment is exclusive on purpose: it owns the full list of who
// has each policy, so these stay runner-only. if anything else ever needs one,
// add it here, not somewhere else.
// loops over the policies directly so a new one can't be missed in a second map
resource "aws_iam_policy_attachment" "cluster_runner" {
  for_each   = aws_iam_policy.cluster_runner
  name       = "${local.cluster_runner.role_name}-${each.key}"
  roles      = [aws_iam_role.cluster_runner.name]
  policy_arn = each.value.arn
}

// one managed policy per document, e.g. cluster_runner["network"].
// eks_node uses the eks_role document (the IAM roles EKS itself uses)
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
  name   = "${local.cluster_runner.role_name}-${each.key}"
  policy = each.value
}
