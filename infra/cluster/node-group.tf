// managed node group, private subnets only. t3.large (2 vCPU, 8 GiB) instead
// of the EKS default t3.medium (4 GiB) for more memory headroom for system
// pods and add-ons. on-demand, 2-4 nodes. GPU group comes later.
// node role and its policies are in iam.tf.
// depends_on: nodes need their IAM policies and the route to the NAT before
// they start, or they fail to join (NodeCreationFailure); on destroy this
// also keeps both until the nodes are gone
resource "aws_eks_node_group" "this" {
  cluster_name  = aws_eks_cluster.this.name
  node_role_arn = aws_iam_role.node_group.arn
  subnet_ids    = values(aws_subnet.private)[*].id

  instance_types = ["t3.large"]

  scaling_config {
    desired_size = 2
    max_size     = 4
    min_size     = 2
  }
  depends_on = [
    aws_iam_role_policy_attachment.node_group,
    aws_route_table_association.private,
  ]
}