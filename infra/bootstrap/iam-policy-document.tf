// policy documents for the cluster runner role (and, at the bottom, the human
// EKS admin user/role). created + attached in iam-policies.tf
//
// how it's scoped:
//   - names/ARNs use local.project.name wherever the service allows it
//   - EC2 create/change uses "*" resources + Project tag conditions. that's a
//     choice - plenty of EC2 actions take ARNs too
//   - the cluster stack has to tag everything Project = local.project.name
//     (default_tags). nothing in here sets that up
//   - region is pinned with ARNs or aws:RequestedRegion. S3 is scoped by
//     bucket/object name, IAM is global
//
// these are allows, not a boundary - other policies can still add more.
// a matching tag only means "this project", not "this role created it".
//
// not covered yet: RunInstances and inline role policies, so no promise a full
// cluster apply/destroy works with just this.
//
// values from locals.tf:
//   local.project.name = "vllm-eks-serving-stack"
//   local.aws.region   = "eu-west-2"
//   local.aws.account  = var.account_id

locals {
  // the tag every tag-conditioned statement below looks for
  tag_key   = "Project"
  tag_value = local.project.name

  // ARN prefixes - writing these out in full every time got unreadable fast
  ec2_arn  = "arn:aws:ec2:${local.aws.region}:${local.aws.account}"
  eks_arn  = "arn:aws:eks:${local.aws.region}:${local.aws.account}"
  kms_arn  = "arn:aws:kms:${local.aws.region}:${local.aws.account}"
  logs_arn = "arn:aws:logs:${local.aws.region}:${local.aws.account}"
  ecr_arn  = "arn:aws:ecr:${local.aws.region}:${local.aws.account}"
  iam_arn  = "arn:aws:iam::${local.aws.account}"

  // EC2 calls that create something and tag it in the same request.
  // used by TagOnCreate (RetagOwned handles tag edits later)
  ec2_create_actions = [
    "CreateVpc",
    "CreateSubnet",
    "CreateInternetGateway",
    "AllocateAddress",
    "CreateNatGateway",
    "CreateRouteTable",
    "CreateSecurityGroup",
    "CreateLaunchTemplate",
  ]
}

data "aws_iam_policy_document" "cluster_runner_trust" {
  // me from my laptop - backup so I can still destroy the cluster if CI breaks
  statement {
    sid     = "BootstrapRunnerUser"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.aws.account}:user/${var.bootstrap_runner}"]
    }
  }

  // github actions, short-lived OIDC token, no stored keys
  statement {
    sid     = "GitHubActions"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    // token has to be meant for STS
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    // ...and come from a job in my repo's cluster environment. no wildcard:
    // branches and PRs get a different subject and can't match. the environment
    // itself only allows main (github.tf). the subject uses github's immutable
    // format (owner@id/repo@id), see local.github_oidc_subject in github.tf
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.github_oidc_subject]
    }
  }
}
// -----------------------------------------------------------------------------
// Terraform state
// -----------------------------------------------------------------------------
// read/write only the state file and its lock file. other attached policies
// could still give more

data "aws_iam_policy_document" "s3" {
  // listing the whole bucket, no s3:prefix condition. terraform HEADs the state
  // file first, and when it doesn't exist yet S3 answers 404 only if the caller
  // has ListBucket - otherwise 403 and init fails. a HEAD carries no s3:prefix,
  // so the old prefix condition never matched (see TROUBLESHOOTING.md).
  // cost: the role can see object names across the whole bucket, not contents.
  // a dedicated state bucket for this project would remove that
  statement {
    sid       = "StateBucketList"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.bucket_name}"]
  }

  statement {
    sid     = "StateObjects"
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:PutObject"]
    resources = [
      "arn:aws:s3:::${var.bucket_name}/${local.project.cluster_state_key}",
    ]
  }
  // unlocking deletes the lock file. it never needs to delete the state
  statement {
    sid     = "StateLockFile"
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "arn:aws:s3:::${var.bucket_name}/${local.project.cluster_state_key}.tflock"
    ]
  }
}


// -----------------------------------------------------------------------------
// Network (VPC, subnets, gateways, routes)
// -----------------------------------------------------------------------------
// "*" resources + Project tag:
//   create -> tag has to be in the request
//   change -> resource has to already have the tag (where AWS supports it)
// anything else with the same tag matches too, so this isn't ownership.
// still need to check each action actually supports these conditions

data "aws_iam_policy_document" "network" {
  statement {
    sid    = "NetworkCreateTagged"
    effect = "Allow"
    actions = [
      "ec2:CreateVpc",
      "ec2:CreateSubnet",
      "ec2:CreateInternetGateway",
      "ec2:AllocateAddress",
      "ec2:CreateNatGateway",
      "ec2:CreateRouteTable",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.tag_key}"
      values   = [local.tag_value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  // creates that go *into* an existing resource are also authorized against
  // that parent, and the parent row only supports aws:ResourceTag, never
  // aws:RequestTag (AWS service authorization reference, checked 2026-12-03):
  //   CreateSubnet     -> vpc* (required)
  //   CreateRouteTable -> vpc* (required)
  //   CreateNatGateway -> subnet, vpc, elastic-ip (checked when involved)
  // so NetworkCreateTagged above covers the new resource and this covers the
  // parent. without it CreateSubnet fails with 403 on the vpc ARN.
  // the parent only has to carry the Project tag - same "this project, not
  // this role" caveat as everywhere else
  statement {
    sid    = "NetworkCreateInTaggedParent"
    effect = "Allow"
    actions = [
      "ec2:CreateSubnet",
      "ec2:CreateRouteTable",
      "ec2:CreateNatGateway",
    ]
    resources = [
      "${local.ec2_arn}:vpc/*",
      "${local.ec2_arn}:subnet/*",
      "${local.ec2_arn}:elastic-ip/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }

  statement {
    sid    = "NetworkChangeOwned"
    effect = "Allow"
    actions = [
      "ec2:ModifyVpcAttribute",
      "ec2:DeleteVpc",
      "ec2:ModifySubnetAttribute",
      "ec2:DeleteSubnet",
      "ec2:AttachInternetGateway",
      "ec2:DetachInternetGateway",
      "ec2:DeleteInternetGateway",
      "ec2:ReleaseAddress",
      "ec2:DisassociateAddress",
      "ec2:DeleteNatGateway",
      "ec2:DeleteRouteTable",
      // routes/associations get authorized against their parent resources.
      // haven't verified each one works with the tag condition yet
      "ec2:CreateRoute",
      "ec2:DeleteRoute",
      "ec2:AssociateRouteTable",
      "ec2:DisassociateRouteTable",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  // DisassociateAddress is authorized against the elastic-ip AND the
  // network-interface it's attached to (AWS service reference ec2.json,
  // checked 2026-12-05). NetworkChangeOwned covers the Project-tagged EIP,
  // but the NAT gateway's ENI is created by AWS without our tags, so the tag
  // condition can never match it and destroy failed with 403. this allows the
  // ENI side only, in this account/region. both sides must be allowed, so the
  // runner can still only disassociate Project-tagged EIPs.
  // not yet verified by a destroy run
  statement {
    sid       = "NetworkDisassociateEipFromEni"
    effect    = "Allow"
    actions   = ["ec2:DisassociateAddress"]
    resources = ["${local.ec2_arn}:network-interface/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  // tagging only as part of a create call, not tagging random existing stuff.
  // CreateAction values are action names without the ec2: prefix
  statement {
    sid       = "TagOnCreate"
    effect    = "Allow"
    actions   = ["ec2:CreateTags"]
    resources = ["${local.ec2_arn}:*/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = local.ec2_create_actions
    }
  }

  // later tag edits - resource needs the Project tag already, whoever made it
  statement {
    sid       = "RetagOwned"
    effect    = "Allow"
    actions   = ["ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["${local.ec2_arn}:*/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }

  // terraform refresh needs Describe*. broad, only pinned to the region
  statement {
    sid       = "Ec2ReadOnly"
    effect    = "Allow"
    actions   = ["ec2:Describe*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }
}


// -----------------------------------------------------------------------------
// Security groups
// -----------------------------------------------------------------------------
// create needs the Project tag in the request (cluster stack, via default_tags).
// changes only on tagged SGs in this account/region

data "aws_iam_policy_document" "security_group" {
  statement {
    sid       = "SgCreateTagged"
    effect    = "Allow"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.tag_key}"
      values   = [local.tag_value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  statement {
    sid    = "SgChangeOwned"
    effect = "Allow"
    actions = [
      "ec2:DeleteSecurityGroup",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupEgress",
    ]
    resources = ["${local.ec2_arn}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }

  // when a rule is created with tags, AWS also checks the new
  // security-group-rule resource. the SG itself still needs the tag (above)
  statement {
    sid    = "SgRules"
    effect = "Allow"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
    ]
    resources = ["${local.ec2_arn}:security-group-rule/*"]
  }
}


// -----------------------------------------------------------------------------
// Nodes
// -----------------------------------------------------------------------------
// launch templates, EKS AMI lookups, ASG describe.
//
// RunInstances is missing for now. AWS says whoever calls CreateNodegroup /
// UpdateNodegroupVersion needs RunInstances + CreateTags when a launch template
// tags instances - the service-linked role doesn't cover it. sort this out
// before using launch templates.
// https://docs.aws.amazon.com/eks/latest/userguide/launch-templates.html

data "aws_iam_policy_document" "node" {
  statement {
    sid       = "LaunchTemplateCreateTagged"
    effect    = "Allow"
    actions   = ["ec2:CreateLaunchTemplate"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.tag_key}"
      values   = [local.tag_value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  statement {
    sid    = "LaunchTemplateChangeOwned"
    effect = "Allow"
    actions = [
      "ec2:CreateLaunchTemplateVersion",
      "ec2:DeleteLaunchTemplate",
    ]
    resources = ["${local.ec2_arn}:launch-template/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }

  // public parameters AWS publishes (latest EKS AMI per version).
  // empty account field in the ARN: AWS owns them, not me
  statement {
    sid       = "EksAmiLookup"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:${local.aws.region}::parameter/aws/service/eks/*"]
  }

  // broad ASG describe, only pinned to the region
  statement {
    sid       = "AutoScalingReadOnly"
    effect    = "Allow"
    actions   = ["autoscaling:Describe*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }
}


// -----------------------------------------------------------------------------
// EKS
// -----------------------------------------------------------------------------
// cluster has to be named exactly local.project.name or none of this matches.
// node groups, add-ons and access entries all hang off that name

data "aws_iam_policy_document" "eks" {
  statement {
    sid    = "EksOwnCluster"
    effect = "Allow"
    actions = [
      // cluster itself
      "eks:CreateCluster",
      "eks:DeleteCluster",
      "eks:DescribeCluster",
      "eks:DescribeUpdate",       // check progress of config/version changes
      "eks:UpdateClusterConfig",  // e.g. changing which IPs can reach the API
      "eks:UpdateClusterVersion", // Kubernetes upgrades
      // node groups
      "eks:CreateNodegroup",
      "eks:DeleteNodegroup",
      "eks:DescribeNodegroup",
      "eks:UpdateNodegroupConfig",  // scaling, labels
      "eks:UpdateNodegroupVersion", // new node images
      "eks:ListNodegroups",
      // add-ons (coredns, kube-proxy, vpc-cni, pod identity agent)
      "eks:CreateAddon",
      "eks:DeleteAddon",
      "eks:UpdateAddon",
      "eks:DescribeAddon",
      "eks:ListAddons",
      // access entries (who can use the cluster API)
      "eks:CreateAccessEntry",
      "eks:DeleteAccessEntry",
      "eks:DescribeAccessEntry",
      "eks:ListAccessEntries",
      "eks:AssociateAccessPolicy",
      "eks:DisassociateAccessPolicy",
      "eks:ListAssociatedAccessPolicies",
      // tags
      "eks:TagResource",
      "eks:UntagResource",
      "eks:ListTagsForResource",
    ]
    resources = [
      "${local.eks_arn}:cluster/${local.project.name}",
      "${local.eks_arn}:nodegroup/${local.project.name}/*/*",
      "${local.eks_arn}:addon/${local.project.name}/*/*",
      "${local.eks_arn}:access-entry/${local.project.name}/*",
    ]
  }

  // account/region-wide lookups, incl. which add-on versions fit the k8s version
  statement {
    sid    = "EksReadOnly"
    effect = "Allow"
    actions = [
      "eks:DescribeAddonVersions",
      "eks:ListClusters",
      "eks:ListAccessPolicies",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }
}


// -----------------------------------------------------------------------------
// IAM: the roles EKS itself uses
// -----------------------------------------------------------------------------
// the risky bit. create role + attach policy + pass role = it can give itself
// admin if I'm careless, so each one is fenced off separately.
// no region condition anywhere here - IAM is global.
//
// roles need no path and a name starting with local.project.name. set the
// cluster/node role names explicitly, module defaults vary by version.
// e.g. "vllm-eks-serving-stack-node-cpu"

data "aws_iam_policy_document" "eks_role" {
  statement {
    sid    = "OwnRoles"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:TagRole",
      "iam:UntagRole",
      // Terraform checks these before deleting a role (it has to be empty)
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = ["${local.iam_arn}:role/${local.project.name}*"]
  }

  // creating a managed node group looks up EKS's node group service-linked
  // role. read-only, and only that one exact role: it sits outside the project
  // prefix, so OwnRoles above doesn't cover it. creating it the first time is
  // ServiceLinkedRoles below
  statement {
    sid       = "CheckNodegroupServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:GetRole"]
    resources = ["${local.iam_arn}:role/aws-service-role/eks-nodegroup.amazonaws.com/AWSServiceRoleForAmazonEKSNodegroup"]
  }

  // only these AWS policies + our own prefixed ones. AdministratorAccess isn't
  // on the list, but a project policy could be just as broad (see TODO below)
  statement {
    sid       = "AttachOnlyEksPolicies"
    effect    = "Allow"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["${local.iam_arn}:role/${local.project.name}*"]

    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values = [
        "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy",
        "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
        "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
        "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
        "${local.iam_arn}:policy/${local.project.name}*",
      ]
    }
  }

  // custom policies from the cluster stack need the project prefix to match.
  //
  // TODO: this still lets the runner write any policy content and attach it to
  // a matching role -> privilege escalation. fix = a permissions boundary
  // required on every covered role, that can't be skipped or removed. not done
  // yet (see SECURITY.md)
  statement {
    sid    = "OwnPolicies"
    effect = "Allow"
    actions = [
      "iam:CreatePolicy",
      "iam:DeletePolicy",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
      "iam:TagPolicy",
    ]
    resources = ["${local.iam_arn}:policy/${local.project.name}*"]
  }

  // PassRole is how the cluster role gets handed to EKS and the node role to the
  // node group. only our roles, and only to those two services
  statement {
    sid       = "PassOwnRolesToEks"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.iam_arn}:role/${local.project.name}*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["eks.amazonaws.com", "ec2.amazonaws.com"]
    }
  }

  // AWS creates these helper roles itself the first time a service is used in
  // the account. after the first apply they exist, but a fresh account needs this once
  statement {
    sid       = "ServiceLinkedRoles"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["${local.iam_arn}:role/aws-service-role/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "eks.amazonaws.com",
        "eks-nodegroup.amazonaws.com",
        "autoscaling.amazonaws.com",
      ]
    }
  }

  // IRSA needs an OIDC provider for the cluster's issuer. the * is the generated
  // issuer ID - it matches any EKS issuer in this account/region, not just ours
  statement {
    sid    = "ClusterOidcProvider"
    effect = "Allow"
    actions = [
      "iam:CreateOpenIDConnectProvider",
      "iam:DeleteOpenIDConnectProvider",
      "iam:GetOpenIDConnectProvider",
      "iam:TagOpenIDConnectProvider",
    ]
    resources = ["${local.iam_arn}:oidc-provider/oidc.eks.${local.aws.region}.amazonaws.com/id/*"]
  }

  // no Put/Get/DeleteRolePolicy (inline policies). might be needed depending on
  // the module version - managed policy perms don't cover inline ones
}


// -----------------------------------------------------------------------------
// KMS: the key that encrypts Kubernetes Secrets
// -----------------------------------------------------------------------------
// only matters if the cluster stack creates its own key (depends on module
// version/inputs). create needs the Project request tag, manage needs the tag
// on the key, aliases have their own ARN scope.
// tag-based key management is still an open risk - see SECURITY.md

data "aws_iam_policy_document" "kms" {
  // "*" resources, but needs the request tag + region
  statement {
    sid       = "KeyCreateTagged"
    effect    = "Allow"
    actions   = ["kms:CreateKey", "kms:TagResource"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.tag_key}"
      values   = [local.tag_value]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }

  statement {
    sid    = "KeyManageOwned"
    effect = "Allow"
    actions = [
      "kms:DescribeKey",
      "kms:ScheduleKeyDeletion", // keys can't be deleted instantly, only scheduled (7-30 days)
      "kms:GetKeyPolicy",
      "kms:PutKeyPolicy",
      "kms:GetKeyRotationStatus",
      "kms:EnableKeyRotation",
      "kms:ListResourceTags",
      // alias calls are checked against both the key and the alias,
      // so they're here and in OwnAliases below
      "kms:CreateAlias",
      "kms:DeleteAlias",
    ]
    resources = ["${local.kms_arn}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }

  statement {
    sid       = "OwnAliases"
    effect    = "Allow"
    actions   = ["kms:CreateAlias", "kms:DeleteAlias"]
    resources = ["${local.kms_arn}:alias/eks/${local.project.name}*"]
  }

  // grants only when an AWS service asks for one on my behalf.
  // GrantIsForAWSResource checks that - it doesn't limit who the grantee is
  // https://docs.aws.amazon.com/kms/latest/developerguide/grant-authorization.html
  statement {
    sid       = "GrantsForAwsServicesOnly"
    effect    = "Allow"
    actions   = ["kms:CreateGrant"]
    resources = ["${local.kms_arn}:key/*"]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.tag_key}"
      values   = [local.tag_value]
    }
  }
}


// -----------------------------------------------------------------------------
// CloudWatch Logs
// -----------------------------------------------------------------------------
// EKS control-plane logs go to /aws/eks/<cluster name>/cluster.
// the cluster stack has to set the retention period

data "aws_iam_policy_document" "logs" {
  statement {
    sid    = "OwnLogGroup"
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:PutRetentionPolicy",
      "logs:TagResource",
      "logs:ListTagsForResource",
    ]
    resources = ["${local.logs_arn}:log-group:/aws/eks/${local.project.name}/*"]
  }

  // can't be narrowed to a single log group
  statement {
    sid       = "LogsReadOnly"
    effect    = "Allow"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.aws.region]
    }
  }
}


// -----------------------------------------------------------------------------
// ECR (Phase 7: the gateway image)
// -----------------------------------------------------------------------------
// open question: the repo should outlive the cluster (I destroy the cluster
// every session but want to keep my images). might belong in bootstrap
// instead. leaving it here for now.

data "aws_iam_policy_document" "ecr" {
  statement {
    sid    = "OwnRepositories"
    effect = "Allow"
    actions = [
      "ecr:CreateRepository",
      "ecr:DeleteRepository",
      "ecr:DescribeRepositories",
      "ecr:PutLifecyclePolicy", // keep only the last N images
      "ecr:GetLifecyclePolicy",
      "ecr:PutImageScanningConfiguration",
      // tags
      "ecr:TagResource",
      "ecr:ListTagsForResource",
    ]
    resources = ["${local.ecr_arn}:repository/${local.project.name}*"]
  }
}


// -----------------------------------------------------------------------------
// EKS cluster admin (human), not the runner
// -----------------------------------------------------------------------------
// three documents: the role's trust, the user's permission to assume it, and
// the role's own (tiny) AWS permissions. Kubernetes permissions come from the
// EKS access entry in the cluster stack, not from anything here

// who can assume the admin role: only the eks-cluster-admin user, only with
// MFA. aws:MultiFactorAuthPresent is absent (not false) for long-term keys
// without MFA, so Bool "true" denies those too
data "aws_iam_policy_document" "eks_cluster_admin_trust" {
  statement {
    sid     = "AdminUserWithMfa"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = [aws_iam_user.eks_cluster_admin.arn]
    }

    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
  }
}

// what the user can do: assume that one role, nothing else
data "aws_iam_policy_document" "eks_cluster_admin_assume" {
  statement {
    sid       = "AssumeAdminRoleOnly"
    effect    = "Allow"
    actions   = ["sts:AssumeRole"]
    resources = [aws_iam_role.eks_cluster_admin_role.arn]
  }
}

// what the role can do in AWS: read the cluster's endpoint and CA, which is
// all `aws eks update-kubeconfig` needs. `aws eks get-token` needs no IAM
// permission (it presigns sts:GetCallerIdentity)
data "aws_iam_policy_document" "eks_cluster_admin_describe" {
  statement {
    sid       = "DescribeOwnCluster"
    effect    = "Allow"
    actions   = ["eks:DescribeCluster"]
    resources = ["${local.eks_arn}:cluster/${local.project.name}"]
  }
}
