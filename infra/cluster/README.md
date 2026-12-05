# Cluster

The stack that builds the actual infrastructure: network, EKS, node groups and
everything on top. It runs from GitHub Actions ([cd.yml](../../.github/workflows/cd.yml))
as the cluster runner role that [bootstrap](../bootstrap/README.md) creates.

Early days. It has the full network (VPC, subnets, internet gateway, one NAT,
public and private routing), an ECR repository, the EKS control plane with
KMS-encrypted Secrets and access entries, and one CPU managed node group.

On 2026-12-03 CD applied the network, ECR and the control plane (without
encryption, access entries or nodes), and it was all destroyed afterwards.
Everything added since (private routing, KMS, access, node group) has **not
been applied yet**.

## What's in it so far

| Piece | Where | State |
| --- | --- | --- |
| Provider, S3 backend, account guard | `terraform.tf` | done |
| Address plan, AZs, ports | `locals.tf` | done |
| VPC | `vpc.tf` | applied once, destroyed |
| Subnets (2 public, 2 private) | `vpc.tf` | applied once, destroyed |
| Internet gateway, public route table | `vpc.tf` | applied once, destroyed |
| Elastic IP + one NAT gateway (first AZ) | `vpc.tf` | written, not applied |
| Private route table (via the NAT) | `vpc.tf` | written, not applied |
| ECR repository for the gateway image | `ecr.tf` | applied once, destroyed |
| Security groups | | planned (EKS-managed cluster SG only for now) |
| EKS cluster role (`AmazonEKSClusterPolicy`) | `iam.tf` | applied once, destroyed |
| EKS control plane + log group | `eks.tf` | applied once (older version), destroyed |
| KMS key for Secrets encryption | `kms.tf` | written, not applied |
| Admin access entry + `AmazonEKSClusterAdminPolicy` | `eks.tf` | written, not applied |
| CPU managed node group + node role | `node-group.tf`, `iam.tf` | written, not applied |
| GPU node group | | planned |

## Network plan

Everything is cut from one `/16`, so subnets can't overlap and there's room to
grow. Values live in `locals.tf`.

| | Value |
| --- | --- |
| Region | `eu-west-2` |
| VPC CIDR | `10.0.0.0/16` |
| AZs | the first 2 available in the region (looked up, not hardcoded) |
| Subnet size | `/20` (4,096 addresses, 4,091 usable) |

`cidrsubnet(vpc_cidr, 4, index)` turns the `/16` into sixteen `/20` blocks.
Public subnets take index 0-1 and private take 8-9, so the gap leaves space
for more of either later.

| Subnet | Index | CIDR (if the AZs are a, b) |
| --- | --- | --- |
| public, AZ 1 | 0 | `10.0.0.0/20` |
| public, AZ 2 | 1 | `10.0.16.0/20` |
| private, AZ 1 | 8 | `10.0.128.0/20` |
| private, AZ 2 | 9 | `10.0.144.0/20` |

Private subnets are big on purpose: with the VPC CNI every pod gets a VPC IP.

### The VPC

`aws_vpc.main` in `vpc.tf`:

- CIDR from `local.network.vpc_cidr`
- `enable_dns_support` and `enable_dns_hostnames` on. EKS nodes need both to
  resolve the cluster endpoint, and private VPC endpoints need hostnames
- tagged `Name = vllm-eks-serving-stack-vpc`, plus `Project` from the
  provider's `default_tags`

No VPC flow logs yet: Trivy **AWS-0178 (medium)**, not suppressed. Flow logs
need a log group and an IAM role for delivery, and the runner would need
`ec2:CreateFlowLogs`.

### Why four subnets

- EKS needs the cluster's subnets in **at least two AZs**, so two is the floor.
- Each AZ gets a **public** subnet (internet-facing load balancers; the NAT
  gateway sits in the first one) and a **private** one (all nodes and pods). Nodes never get public IPs.
- Three AZs (six subnets) would ride out an AZ outage with more headroom and
  give the GPU node group more places to find capacity (and another NAT
  gateway, if NAT ever goes per-AZ). Moving to three is a one-number change in
  `locals.tf` (`slice(..., 0, 2)`) and the CIDR indexes still don't overlap. Not done yet:
  check which eu-west-2 AZs actually offer the chosen GPU instance type first.

### The subnets

`aws_subnet.public` and `aws_subnet.private` in `vpc.tf`, one per AZ via
`for_each` over `local.network.public_subnets` / `private_subnets`. Those are
maps keyed by AZ name (`{ az, cidr }`), so resource addresses look like
`aws_subnet.private["eu-west-2a"]` and stay put if an AZ is added later.

- tagged `Name = vllm-eks-serving-stack-public-<az>` / `-private-<az>`
- public subnets set `map_public_ip_on_launch = true`. Nothing is meant to
  launch instances there (nodes go private; NAT and load balancers bring their
  own addresses), so this may be dropped later
- public subnets use the public route table (out through the internet
  gateway); private subnets use the private route table (out through the NAT).
  The route tables are what make a subnet public or private
- load balancer tags for the AWS Load Balancer Controller's subnet discovery:
  public subnets `kubernetes.io/role/elb = 1` (internet-facing load
  balancers), private subnets `kubernetes.io/role/internal-elb = 1` (internal
  ones). They only tell the controller where to place load balancers; they
  don't change routing. No `kubernetes.io/cluster/<name>` tag, since one
  cluster owns this VPC

### Internet gateway and public routing

- `aws_internet_gateway.main`, attached to the VPC, tagged
  `Name = vllm-eks-serving-stack-igw`
- `aws_route_table.public`: one table shared by both public subnets, with a
  default route `0.0.0.0/0` to the internet gateway. No `Name` tag yet, only
  `Project` from `default_tags`
- `aws_route_table_association.public`: `for_each` over `aws_subnet.public`,
  so one association per public subnet, keyed by AZ like the subnets

One public table is enough because every public subnet routes the same way.

### NAT gateway

Gives the private subnets outbound internet (image pulls from ECR and public
registries, model downloads) without giving nodes public IPs.

- `aws_eip.nat`: Elastic IP (`domain = "vpc"`), tagged
  `Name = vllm-eks-serving-stack-nat-eip`. It's the public source address
  outside services see for node traffic
- `aws_nat_gateway.main`: in the **first AZ's public subnet**
  (`aws_subnet.public[local.network.azs[0]]`), tagged
  `Name = vllm-eks-serving-stack-nat`

**One NAT, not one per AZ.** A NAT gateway is billed per hour and per GB, and
this cluster is destroyed often, so one is the cheaper choice. What it costs:

- if the first AZ fails, private subnets in **both** AZs lose outbound internet
- traffic from the second AZ's private subnet crosses AZs to reach the NAT,
  which AWS charges for
- per-AZ NAT is a `for_each` over the public subnets plus one private route
  table per AZ, if that's ever worth the cost

The private route table (below) sends the private subnets' `0.0.0.0/0`
through it. The EIP and NAT are billed from the moment they're created.
`aws_nat_gateway` has `depends_on = [aws_internet_gateway.main]`, as the
Terraform provider docs recommend, so the IGW exists first.

Runner permissions: `ec2:AllocateAddress` and `ec2:CreateNatGateway` need the
Project request tag, and `CreateNatGateway` is also checked against the subnet
and Elastic IP (the `NetworkCreateInTaggedParent` statement in bootstrap).

### Private routing

- `aws_route_table.private`: one table for both private subnets (there's only
  one NAT, so they route the same way), default route `0.0.0.0/0` to
  `aws_nat_gateway.main`, tagged `Name = vllm-eks-serving-stack-private-rt`
- `aws_route_table_association.private`: `for_each` over `aws_subnet.private`,
  keyed by AZ

This is what lets nodes pull images and reach AWS APIs, so the node group
depends on it.

## ECR

`aws_ecr_repository.this` in `ecr.tf`, named `local.project.ecr_repo_name`
(`vllm-eks-serving-stack`). The runner's ECR policy in bootstrap only matches
repositories starting with that name.

- `image_tag_mutability = "IMMUTABLE"`: a pushed tag can't be overwritten, so
  builds need a fresh tag (e.g. the git SHA). Fixes Trivy **AWS-0031 (high)**
- `scan_on_push = true`: ECR basic scanning on every push. Results are only
  shown in ECR, nothing blocks a deploy on them yet. Fixes Trivy
  **AWS-0030 (high)**
- encrypted with ECR's default AES256, not a KMS key. Trivy reports
  **AWS-0033 (low)**; accepted for now because a KMS key would mean more KMS
  permissions on the runner. Not suppressed
- no `force_delete`: destroying the cluster stack fails while the repo still
  holds images. Intentional for now, since the images should outlive a routine
  destroy. Whether the repo belongs in bootstrap instead is still open
- changing tag mutability later would need `ecr:PutImageTagMutability`, which
  the runner doesn't have; it's only set at create time

## EKS control plane

`aws_eks_cluster.this` in `eks.tf`, named exactly `vllm-eks-serving-stack`
(the runner's EKS policy only matches that name).

- **Cluster role** (`iam.tf`): `vllm-eks-serving-stack-cluster`, trusted only
  by `eks.amazonaws.com` (`sts:AssumeRole`, `sts:TagSession`), with
  `AmazonEKSClusterPolicy`. Attached with `aws_iam_role_policy_attachment`:
  the exclusive `aws_iam_policy_attachment` would detach that AWS-managed
  policy from every other role in the account
- **Subnets**: all four, public and private
- **Endpoint**: private access on (nodes). Public access on, but only from
  `admin_cidr`, which must be a single `/32`. Trivy AWS-0040 and AWS-0041 are
  accepted inline in `eks.tf` and explained in [SECURITY.md](../../SECURITY.md).
  GitHub-hosted runners can't reach the Kubernetes API
- **Logs**: all five control-plane log types, into
  `/aws/eks/vllm-eks-serving-stack/cluster`, which terraform creates first with
  7-day retention so EKS doesn't make a never-expiring one. Trivy
  **AWS-0017 (low)**: the log group isn't encrypted with a KMS key (CloudWatch
  still encrypts it with AWS-owned keys). Accepted for now, not suppressed: it
  would need a key policy allowing CloudWatch Logs
- **Secrets encryption**: `encryption_config` with the key in `kms.tf` (see
  below). Fixes Trivy **AWS-0039 (high)**. Can't be turned off once on
- **Access**: `authentication_mode = "API"` (access entries only, no
  `aws-auth` ConfigMap) and `bootstrap_cluster_creator_admin_permissions =
  false`, so the CI runner that creates the cluster is **not** a Kubernetes
  admin. Both are effectively create-time; changing them later means replacing
  the cluster (fine while it's destroyed between sessions)
- depends on the role's policy attachment and the log group, so destroy
  removes the cluster before either

### KMS key

`aws_kms_key.kms` in `kms.tf`, used only for Secrets encryption.

- rotation on, 30-day deletion window. Destroying the stack leaves the key
  *pending deletion* for 30 days (cancellable); the next apply makes a new key
- default key policy (account root), so IAM decides who can use it. The
  runner creates and manages it through the tag-conditioned KMS statements in
  bootstrap; the open KMS tagging risk in [SECURITY.md](../../SECURITY.md)
  applies to this key
- no alias yet (`alias/eks/vllm-eks-serving-stack*` is what the runner may
  create)

### Admin access

- `aws_eks_access_entry.this`: registers the bootstrap admin role
  (`var.eks_cluster_admin_role_arn`) as a `STANDARD` principal
- `aws_eks_access_policy_association.admin`: gives it
  `AmazonEKSClusterAdminPolicy`, cluster-wide

That's the only Kubernetes admin. The role is assumed by the bootstrap admin
user with MFA, see [bootstrap EKS admin access](../bootstrap/README.md#eks-admin-access).
`kubectl` also has to come from `admin_cidr` because of the endpoint limit.

## Node group

`aws_eks_node_group.this` in `node-group.tf`:

- private subnets only, 2 nodes desired, min 2, max 4
- `instance_types = ["t3.large"]` (2 vCPU, 8 GiB) instead of the EKS default
  `t3.medium` (4 GiB), for memory headroom for system pods and add-ons. No
  `capacity_type`, so on-demand. No launch template, so the runner doesn't need
  `ec2:RunInstances` (EKS's service-linked role launches the instances)
- `depends_on` the node role's policy attachments and the private route
  table associations: nodes that start without either fail to join
  (`NodeCreationFailure`), and on destroy both stay until the nodes are gone

Node role (`iam.tf`): `vllm-eks-serving-stack-node-group`, trusted by
`ec2.amazonaws.com`, with `AmazonEKSWorkerNodePolicy`,
`AmazonEC2ContainerRegistryReadOnly` and `AmazonEKS_CNI_Policy` (all on the
runner's `AttachOnlyEksPolicies` allowlist), attached non-exclusively for the
same reason as the cluster role. The CNI policy on the node role is the
simple setup; moving it to an IRSA/Pod Identity role for `aws-node` is
tighter.

Cost while running: control plane, NAT gateway, 2 x `t3.large`, logs.

## Ports

Named in `locals.tf` so security groups can refer to `local.ports.vllm`
instead of a bare number.

| Name | Port |
| --- | --- |
| https | 443 |
| vllm | 8000 |
| router | 8080 |
| prometheus | 9090 |
| grafana | 3000 |

## Inputs

| Variable | What | In CI comes from |
| --- | --- | --- |
| `account_id` | account the provider is allowed to touch (`allowed_account_ids`) | secret `AWS_ACCOUNT_ID` |
| `admin_cidr` | my public IP as `/32` (validated), for the EKS public endpoint and later Grafana | variable `ADMIN_CIDR` |
| `eks_cluster_admin_role_arn` | the bootstrap EKS admin role, given cluster-admin through the access entry | variable `EKS_ADMIN_ROLE_ARN` |

Bootstrap writes all three into the `vllm-eks-serving-stack-cluster` GitHub
environment, along with the runner role ARN and state location. Apply
bootstrap before CD, or the admin role ARN is empty and the plan fails.

## State

S3 backend with a native lock file (`use_lockfile`). In CI the bucket and key
come from the `TF_STATE_BUCKET` and `TF_STATE_KEY` environment variables, and
the runner role can only read and write that one state file and its lock.

For a local backend-free check, copy `backend.hcl.example` to `backend.hcl`
and `terraform.tfvars.example` to `terraform.tfvars`. Both real files are
gitignored.

The state bucket and key are deliberately not in `locals.tf`: they come from
`backend.hcl` locally and `TF_STATE_BUCKET` / `TF_STATE_KEY` in CI.

## Scanner findings

Trivy 0.76.2 on this stack, with nothing suppressed except where marked. The
CI gate fails on high/critical only.

| Finding | Severity | Where | Status |
| --- | --- | --- | --- |
| AWS-0030 ECR scan on push | high | `ecr.tf` | fixed (`scan_on_push`) |
| AWS-0031 ECR mutable tags | high | `ecr.tf` | fixed (`IMMUTABLE`) |
| AWS-0039 Secrets not KMS-encrypted | high | `eks.tf` | fixed (`kms.tf` key) |
| AWS-0038 control-plane logging | medium | `eks.tf` | fixed (all five log types) |
| AWS-0040 public API endpoint | critical | `eks.tf` | accepted, inline `#trivy:ignore`, see [SECURITY.md](../../SECURITY.md) |
| AWS-0041 public CIDR on endpoint | critical | `eks.tf` | accepted, inline `#trivy:ignore` (single `/32`), see SECURITY.md |
| AWS-0178 no VPC flow logs | medium | `vpc.tf` | open, not suppressed |
| AWS-0017 log group not KMS-encrypted | low | `eks.tf` | accepted, not suppressed |
| AWS-0033 ECR not KMS-encrypted | low | `ecr.tf` | accepted, not suppressed |

## Checks without touching AWS

```bash
cd infra/cluster
terraform fmt -check
terraform init -backend=false -lockfile=readonly
terraform validate
```

The same checks run in CI on every push.

## Files

| File | What |
| --- | --- |
| `terraform.tf` | Terraform and AWS provider versions, S3 backend, account guard, default tags |
| `locals.tf` | region, name, address plan, AZ lookup, subnet maps, ECR repo name, ports |
| `variables.tf` | `account_id`, `admin_cidr` (validated `/32`), `eks_cluster_admin_role_arn` |
| `vpc.tf` | VPC, subnets, internet gateway, NAT gateway, public and private route tables |
| `ecr.tf` | ECR repository for the gateway image |
| `iam.tf` | EKS cluster role and node role, with their AWS-managed policies |
| `eks.tf` | EKS control plane, its log group, admin access entry and policy |
| `kms.tf` | KMS key for Secrets encryption |
| `node-group.tf` | CPU managed node group |
| `backend.hcl.example` | backend settings template |
| `terraform.tfvars.example` | input values template |
| `.terraform.lock.hcl` | provider checksums for Linux, Windows and macOS |
| `cluster.sh` | empty, placeholder for a local run script |
