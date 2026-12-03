# Cluster

The stack that builds the actual infrastructure: network, EKS, node groups and
everything on top. It runs from GitHub Actions ([cd.yml](../../.github/workflows/cd.yml))
as the cluster runner role that [bootstrap](../bootstrap/README.md) creates.

Early days. Right now it has the address plan, **the VPC, its four subnets,
an internet gateway, public routing, an ECR repository and the EKS control
plane with its IAM role** (no node groups).
Nothing here has been applied to AWS yet.

## What's in it so far

| Piece | Where | State |
| --- | --- | --- |
| Provider, S3 backend, account guard | `terraform.tf` | done |
| Address plan, AZs, ports | `locals.tf` | done |
| VPC | `vpc.tf` | written, not applied |
| Subnets (2 public, 2 private) | `vpc.tf` | written, not applied |
| Internet gateway, public route table | `vpc.tf` | written, not applied |
| NAT gateway, private route tables | `vpc.tf` | next |
| ECR repository for the gateway image | `ecr.tf` | written, not applied |
| Security groups | | planned |
| EKS cluster role (`AmazonEKSClusterPolicy`) | `iam.tf` | written, not applied |
| EKS control plane + log group | `eks.tf` | written, not applied |
| CPU and GPU node groups | | planned |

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

### Why four subnets

- EKS needs the cluster's subnets in **at least two AZs**, so two is the floor.
- Each AZ gets a **public** subnet (internet-facing load balancer, NAT gateway)
  and a **private** one (all nodes and pods). Nodes never get public IPs.
- Three AZs (six subnets) would ride out an AZ outage with more headroom and
  give the GPU node group more places to find capacity, at the cost of another
  NAT gateway. Moving to three is a one-number change in `locals.tf`
  (`slice(..., 0, 2)`) and the CIDR indexes still don't overlap. Not done yet:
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
- public subnets are associated with the public route table (below). private
  subnets have no route table of their own yet, so they fall back to the VPC's
  main route table: local traffic only, no way out until NAT is added
- not yet tagged with `kubernetes.io/role/elb` / `internal-elb`, which the AWS
  Load Balancer Controller uses to pick subnets. That comes with the cluster

### The VPC

`aws_vpc.main` in `vpc.tf`:

- CIDR from `local.network.vpc_cidr`
- `enable_dns_support` and `enable_dns_hostnames` on. EKS nodes need both to
  resolve the cluster endpoint, and private VPC endpoints need hostnames
- tagged `Name = vllm-eks-serving-stack-vpc`, plus `Project` from the
  provider's `default_tags`

### Internet gateway and public routing

- `aws_internet_gateway.main`, attached to the VPC, tagged
  `Name = vllm-eks-serving-stack-igw`
- `aws_route_table.public`: one table shared by both public subnets, with a
  default route `0.0.0.0/0` to the internet gateway. Has no `Name` tag yet,
  only `Project` from `default_tags`
- `aws_route_table_association.public`: `for_each` over `aws_subnet.public`,
  so one association per public subnet, keyed by AZ like the subnets

One public table is enough because every public subnet routes the same way.
Private subnets will each get their own table later, so each AZ can route
through its own NAT gateway.

Still missing before a cluster can go in: NAT gateway(s), private route
tables, and the load balancer subnet tags.

Trivy flags it with **AWS-0178 (medium): no VPC flow logs**. That's true and
not suppressed. Flow logs need a log group and an IAM role for delivery, so
they'll come with the rest of the network, and the runner's policies may need
`ec2:CreateFlowLogs` added then.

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

The state bucket and key are deliberately not in `locals.tf`: they come from
`backend.hcl` locally and `TF_STATE_BUCKET` / `TF_STATE_KEY` in CI.

## EKS control plane

`aws_eks_cluster.this` in `eks.tf`, named exactly `vllm-eks-serving-stack`
(the runner's EKS policy only matches that name). No node groups yet, and
private subnets have no NAT, so nodes couldn't pull images yet anyway.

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
  7-day retention so EKS doesn't make a never-expiring one. Trivy AWS-0017
  (low, log group not KMS-encrypted) not addressed
- **Secrets encryption**: not set. Trivy **AWS-0039 (high)** is still open and
  fails CI until a KMS key is added or the finding is accepted
- **Access**: `access_config` isn't set, so the provider/EKS defaults decide the
  auth mode and whether the creating role (the runner) becomes cluster admin.
  Set it explicitly before relying on it
- depends on the role's policy attachment and the log group, so destroy
  removes the cluster before either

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

Bootstrap writes both into the `vllm-eks-serving-stack-cluster` GitHub
environment, along with the role ARN and state location.

## State

S3 backend with a native lock file (`use_lockfile`). In CI the bucket and key
come from the `TF_STATE_BUCKET` and `TF_STATE_KEY` environment variables, and
the runner role can only read and write that one state file and its lock.

For a local backend-free check, copy `backend.hcl.example` to `backend.hcl`
and `terraform.tfvars.example` to `terraform.tfvars`. Both real files are
gitignored.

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
| `variables.tf` | `account_id`, `admin_cidr` |
| `vpc.tf` | VPC, subnets, internet gateway, public route table (NAT and private routing to come) |
| `ecr.tf` | ECR repository for the gateway image |
| `iam.tf` | EKS cluster IAM role and its policy attachment |
| `eks.tf` | EKS control plane and its log group |
| `backend.hcl.example` | backend settings template |
| `terraform.tfvars.example` | input values template |
| `.terraform.lock.hcl` | provider checksums for Linux, Windows and macOS |
| `cluster.sh` | empty, placeholder for a local run script |
