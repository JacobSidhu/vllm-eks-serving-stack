// IAM role the EKS control plane assumes to manage AWS resources for the
// cluster (ENIs in the subnets, load balancers for Services, etc).
//
// name has to start with vllm-eks-serving-stack: the runner's OwnRoles,
// AttachOnlyEksPolicies and PassOwnRolesToEks statements (bootstrap) only
// match that prefix.

data "aws_iam_policy_document" "cluster_assume" {
  statement {
    effect = "Allow"
    // TagSession is in AWS's current cluster role trust policy; EKS uses it
    // to pass session tags. no other principal can assume this role
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.name}-cluster"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume.json
}

// aws_iam_role_policy_attachment, not aws_iam_policy_attachment, on purpose.
// AmazonEKSClusterPolicy is an AWS-managed policy shared by the whole
// account; the exclusive aws_iam_policy_attachment would detach it from every
// other role using it. this one only manages this role <-> policy pair
resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

// role the worker nodes (EC2) run as. name keeps the project prefix for the
// runner's IAM scope. same non-exclusive attachment reasoning as above: these
// are AWS-managed policies shared by the account
resource "aws_iam_role" "node_group" {
  name = "${local.name}-node-group"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "node_group" {
  role = aws_iam_role.node_group.name
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
  ])
  policy_arn = each.value

}