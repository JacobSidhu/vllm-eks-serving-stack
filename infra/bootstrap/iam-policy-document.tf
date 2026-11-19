// iam-policy-document.tf
//
// Policy documents intended for the cluster runner role named by
// local.cluster_runner.role_name. Defining these documents does not attach them;
// policy creation and attachment are configured separately in iam-policies.tf.
//
// The general approach:
//   - Resource ARNs use local.project.name where a naming restriction is used.
//   - EC2 creation and network changes use tag conditions with wildcard resources.
//     Many EC2 actions also support resource ARN patterns; tags are the approach
//     chosen here, rather than a consequence of resource IDs being unknown.
//   - The cluster stack must supply Project = local.project.name on creation,
//     for example through provider default_tags. That setup is not defined here.
//   - Most regional access is scoped through ARNs or aws:RequestedRegion.
//     EC2 tagging is restricted to the configured account and region.
//     S3 access is scoped by bucket/object names. IAM resources are global.
//
// These are Allow statements, not an exclusive permissions boundary. Other
// policies can grant additional access. Matching project tags identify resources
// eligible for these statements; they do not prove who created a resource.
//
// RunInstances and inline role policy actions are currently absent. This file
// alone does not establish that a full cluster apply/destroy will succeed.
//
// Current values expected from locals.tf:
//   local.project.name = "vllm-eks-serving-stack"
//   local.aws.region   = "eu-west-2"
//   local.aws.account  = data.aws_caller_identity.current.account_id

locals {
  // Required project tag for the tag-conditioned statements below
  tag_key   = "Project"
  tag_value = local.project.name

  // ARN prefixes. Writing these out in full in every statement got unreadable fast.
  ec2_arn  = "arn:aws:ec2:${local.aws.region}:${local.aws.account}"
  eks_arn  = "arn:aws:eks:${local.aws.region}:${local.aws.account}"
  kms_arn  = "arn:aws:kms:${local.aws.region}:${local.aws.account}"
  logs_arn = "arn:aws:logs:${local.aws.region}:${local.aws.account}"
  ecr_arn  = "arn:aws:ecr:${local.aws.region}:${local.aws.account}"
  iam_arn  = "arn:aws:iam::${local.aws.account}"

  // EC2 calls that create something and tag it in the same request.
  // Used by TagOnCreate; RetagOwned separately permits later tag changes.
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

data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "RoleTrustPolicy"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type = "AWS"
      identifiers = [
        "arn:aws:iam::${local.aws.account}:user/${var.bootstrap_runner}"
      ]
    }
  }
}
// -----------------------------------------------------------------------------
// Terraform state
// -----------------------------------------------------------------------------
// These statements grant object access only to the named state and lock files.
// Bucket listing is restricted to the project's infra prefix. Other attached
// policies may independently grant broader access.

data "aws_iam_policy_document" "s3" {
  statement {
    sid       = "StateBucketList"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.bucket_name}"]

    // ListBucket is a bucket-level action, so limit it to our folder by prefix
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${local.project.name}/infra/*"]
    }
  }

  statement {
    sid     = "StateObjects"
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:PutObject"]
    resources = [
      "arn:aws:s3:::${var.bucket_name}/${local.project.name}/infra/terraform.tfstate",
    ]
  }
  // Unlocking deletes the lock object; it does not need to delete the state.
  statement {
    sid       = "StateLockFile"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${var.bucket_name}/${local.project.name}/infra/terraform.tfstate.tflock"]
  }
}


// -----------------------------------------------------------------------------
// Network (VPC, subnets, gateways, routes)
// -----------------------------------------------------------------------------
// These statements use wildcard resources with project tag conditions:
//   - creation requires Project = local.project.name in the request
//   - changes/deletion require the matching resource tag where AWS supports it
// A matching tag can exist on resources created by another principal. Check each
// action's resource and condition-key support before relying on this grouping.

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
      // Route and association operations authorize against their parent EC2
      // resources. Each action's supported resources and tag conditions must be
      // checked separately; grouping them here does not establish compatibility.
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

  // Intended to permit tagging as part of resource creation, rather than
  // granting unrestricted tagging of existing resources. ec2:CreateAction must
  // match AWS's action-name values (without the ec2: prefix).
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

  // Later tag edits require an existing matching Project tag, regardless of creator.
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

  // Terraform uses discovery calls during refresh. This broad Describe* grant
  // uses wildcard resources and a region condition; resource-level support
  // varies by action.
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
// Creation requires the Project request tag. The cluster stack must supply it,
// for example through default_tags. Changes target matching tagged security
// groups in the configured account and region.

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

  // Tagged rule creation also authorizes the new security-group-rule resource.
  // The security-group permission above still requires a matching Project tag.
  // AWS evaluates the rule resource when the request includes TagSpecifications.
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
// Permissions for launch templates, public EKS AMI parameters and Auto Scaling
// discovery. The cluster stack must be configured to use the covered resources.
//
// ec2:RunInstances is absent. AWS documents that callers of CreateNodegroup or
// UpdateNodegroupVersion need ec2:RunInstances and ec2:CreateTags when tagging
// instances through a launch template. Service-linked roles do not remove that
// caller requirement. Review the permissions before using that configuration.
// Reference: https://docs.aws.amazon.com/eks/latest/userguide/launch-templates.html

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

  // These are public parameters AWS publishes (latest EKS AMI per version).
  // Note the empty account field in the ARN: they're owned by AWS, not me.
  statement {
    sid       = "EksAmiLookup"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:${local.aws.region}::parameter/aws/service/eks/*"]
  }

  // Broad Auto Scaling discovery, scoped here by requested region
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
// The cluster stack must name its cluster exactly local.project.name to match
// these ARNs. Node groups, add-ons and access entries use that cluster name
// in their resource paths.

data "aws_iam_policy_document" "eks" {
  statement {
    sid    = "EksOwnCluster"
    effect = "Allow"
    actions = [
      // cluster itself
      "eks:CreateCluster",
      "eks:DeleteCluster",
      "eks:DescribeCluster",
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
      // Access entries and policy associations configure EKS API-based access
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

  // Account/region-level discovery, including add-on compatibility for the
  // Kubernetes version selected by the cluster stack.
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
// This is the risky part. Anything that can create roles, attach policies and
// pass roles can, if you're careless, hand itself admin. So each piece is
// fenced off separately.
//
// No region condition anywhere here: IAM is global.
//
// Covered roles must have no IAM path and names starting with local.project.name.
// Configure both cluster and node role names accordingly; module defaults depend
// on the selected module version and inputs. With the current project name, an
// example node role name is "vllm-eks-serving-stack-node-cpu".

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

  // This statement permits attachment/detachment of the listed AWS-managed
  // policies and account policies named with the project prefix. It does not
  // directly allow AWS AdministratorAccess, but project policies can contain
  // equally broad permissions; the policy-content risk remains below.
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

  // Any custom managed policies created by the cluster stack must use the
  // project prefix to match these ARNs.
  //
  // TODO: arbitrary policy content can be created and attached to matching roles.
  // Mitigation requires an appropriate permissions boundary on every covered
  // role and enforcement that it cannot be omitted or removed. No such boundary
  // requirement is implemented by these statements.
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
  // node group. Restricted to our roles, and only to those two services.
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
  // the account. After the first successful apply they already exist, but a
  // fresh account needs this once.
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

  // IRSA requires an IAM OIDC provider for the cluster issuer. This ARN pattern
  // covers issuer IDs in the configured region/account, not just this project.
  // The wildcard allows the generated issuer ID.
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

  // Inline policy actions PutRolePolicy / GetRolePolicy / DeleteRolePolicy are
  // absent. Whether they are needed depends on the cluster module version and
  // configuration; managed policy permissions do not cover inline policies.
}


// -----------------------------------------------------------------------------
// KMS: the key that encrypts Kubernetes Secrets
// -----------------------------------------------------------------------------
// These permissions support a customer-managed key if the cluster stack creates
// one for Kubernetes Secrets encryption. Module defaults depend on its version
// and inputs. Key creation requires the Project request tag; key management
// requires a matching resource tag. Alias permissions use their own ARN scope.

data "aws_iam_policy_document" "kms" {
  // Key creation uses wildcard resources with request-tag and region conditions.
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
      // Alias operations are checked against both the key and the alias,
      // so they show up here and in OwnAliases below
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

  // Allows grant creation when an AWS service integrated with KMS sends the
  // request on the principal's behalf. GrantIsForAWSResource checks that request
  // context; it does not itself restrict the grantee to a service principal.
  // Reference: https://docs.aws.amazon.com/kms/latest/developerguide/grant-authorization.html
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
// EKS control-plane logs use /aws/eks/<cluster name>/cluster. These permissions
// allow managing retention; the cluster stack must set the retention period.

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

  // Can't be narrowed to a single log group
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
// Open question: the repo should outlive the cluster (I destroy the cluster
// every session but want to keep my images). It might belong in bootstrap
// instead. Leaving it here for now.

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
      // Supports reading repository tags and applying tag changes
      "ecr:TagResource",
      "ecr:ListTagsForResource",
    ]
    resources = ["${local.ecr_arn}:repository/${local.project.name}*"]
  }
}
