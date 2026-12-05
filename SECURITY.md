# Security notes

This is a development bootstrap for a single AWS account. I have narrowed its
permissions where the current design allows it, and kept the remaining risks
visible here. A green CI run is not a promise that the role cannot escalate its
privileges or that an EKS deployment has been tested.

## How access is scoped today

| Area | Restriction in the code | Limit to keep in mind |
| --- | --- | --- |
| Role trust | One named IAM user in the current account can assume the runner role | No MFA condition is enforced here; access to that user still matters |
| GitHub Actions trust | OIDC tokens must have audience `sts.amazonaws.com` and exactly the immutable subject `repo:<owner>@<owner id>/<repo>@<repo id>:environment:vllm-eks-serving-stack-cluster`. The numeric ids are looked up through the GitHub provider, so a deleted and re-created repo or account with the same name cannot match. Bootstrap creates that environment and limits it to the `main` branch | Anyone who can push to `main` or change a workflow on `main` can still assume the role. There is no required reviewer by default. A repo admin can change the environment's branch rule in GitHub, outside Terraform, until the next apply. Turning off immutable subjects or customizing the OIDC subject template would stop the subject matching. The lookup assumes the owner is a user account, not an organization |
| Values passed to CI | Bootstrap writes the runner role ARN, EKS admin role ARN, region, state bucket, state key and admin CIDR as environment variables, and the account ID as an environment secret | Secrets are masked in logs, but Terraform stores the plain value in bootstrap state. Variables are readable by anyone who can run a workflow in that environment |
| GitHub token for bootstrap | Bootstrap needs a GitHub token to manage the environment and its variable. The script uses `GITHUB_TOKEN` or the `gh` login token | The `gh` login token has broad `repo` scope. Prefer a fine-grained token limited to this repo with Administration and Variables access |
| EKS admin (human) | A dedicated IAM user may only assume one admin role; the role trusts only that user with `aws:MultiFactorAuthPresent`, and its IAM permissions are `eks:DescribeCluster` on the project cluster. Kubernetes rights come from an EKS access entry in the cluster stack. Keys and MFA are created by hand, outside Terraform state | The user's access keys are long-lived; whoever holds them plus the MFA device is cluster admin once the access entry exists. The names use the project prefix, so they sit inside the runner's IAM scope (see below) |
| Sessions | Runner role maximum session duration is one hour | This does not revoke sessions already issued |
| Terraform state | Object read/write names the cluster state and lock files only. `s3:ListBucket` covers the whole state bucket with no prefix condition, because S3 returns 403 instead of 404 for a missing state file without it, and a HEAD request carries no `s3:prefix` | The role can list object names (not contents) of every project in the shared state bucket. A dedicated per-project state bucket would remove this. The bucket's encryption, public-access settings and versioning are managed outside this module |
| State deletion | DeleteObject is allowed on the lock file only | State read/write access is still sensitive |
| EC2 creation | Explicit creation actions require a matching Project request tag and the configured region. `CreateSubnet`, `CreateRouteTable` and `CreateNatGateway` are also authorized against their parent VPC, subnet or Elastic IP, which must already carry the Project tag (`NetworkCreateInTaggedParent`, account/region ARNs) | Any Project-tagged VPC or subnet in the account can host new subnets, route tables and NAT gateways, not only ones this role created. Parent authorization for other create actions still needs a real deployment check |
| EC2 changes | Network mutations require a matching Project resource tag; security groups and launch templates also use account/region ARN scopes. `DisassociateAddress` is also checked against the network interface, which for a NAT gateway is AWS-managed and untagged, so `NetworkDisassociateEipFromEni` allows any network interface in the account/region; the Elastic IP side still needs the Project tag | Tags identify a project, not the creator of a resource. The runner can detach a Project-tagged Elastic IP from any network interface in the region, not only this stack's NAT |
| EC2 tagging | Tag-on-create is limited by ec2:CreateAction; both tagging statements use account/region ARN patterns | Existing matching resources can be retagged, including changing or removing the Project tag |
| EKS | Cluster, node group, add-on and access entry ARNs use the project cluster name | Access-policy association can grant Kubernetes access within that cluster |
| IAM delegation | PassRole is limited to project-prefixed roles and the EKS/EC2 services | Role and policy creation still introduce the escalation risk below |
| Managed policy attachments | The AWS-managed policy allowlist is explicit; custom policies must have the project prefix | A name prefix does not limit a custom policy's contents |
| KMS | Key management checks the project tag; aliases use project-scoped ARNs; grant creation requires AWS service request context | Key policies and the tagging exception below affect the effective protection |
| Logs and ECR | Resource ARNs use the configured account, region and project paths | The module grants management permissions; it does not create hardened log groups or repositories |

The policies use explicit write actions instead of service-wide write wildcards.
Discovery still includes `ec2:Describe*` and `autoscaling:Describe*` with wildcard
resources and a requested-region condition. Some creation actions also use `*`
with request-tag and region conditions. These exceptions are deliberate choices
that need review as the cluster stack grows.

The role does not receive AWS AdministratorAccess directly. That is useful, but
it is not sufficient evidence of least privilege: the custom-policy path below
can still allow equivalent access.

## Risks that still need work

### High: custom IAM policy contents are not bounded

The runner can create project-prefixed policies, attach them to matching roles,
and create matching roles with trust policies. The prefix also includes the
runner's own role and policy names. A new custom policy can contain permissions
far beyond the intended cluster work. The attachment allowlist does not inspect
those contents.

Before using this in a shared account or production, design and enforce a
permissions boundary for all roles this runner can manage, protect the runner's
own role and policies from mutation, and test the resulting paths for escalation.
That boundary is not implemented in this repository. Do not present this role as
a fully enforced least-privilege deployment identity.

### High, depending on existing key policies: KMS tag-based management

`KeyCreateTagged` grants `kms:TagResource` on wildcard resources with a matching
request tag. That is not restricted to creation-time tagging. Where an existing
key policy delegates to IAM, the role may be able to tag another key with this
project value and then satisfy the resource-tag condition for key management.
`kms:PutKeyPolicy` makes that path particularly sensitive.

Review the key policies and separate key creation from ongoing management before
using this in an account containing unrelated customer-managed keys. Do not rely
on the Project tag alone as a boundary. See [AWS's KMS tagging guidance](https://docs.aws.amazon.com/kms/latest/developerguide/tag-authorization.html).

### Medium: the runner can change the human admin role

The EKS admin role (`vllm-eks-serving-stack-eks-cluster-admin-role`) and its
policies start with the project prefix, so they match the runner's
`OwnRoles`, `AttachOnlyEksPolicies`, `OwnPolicies` and `PassOwnRolesToEks`
statements. A CI job could delete the role, attach an allowed AWS-managed EKS
policy or a project-prefixed custom policy to it, or pass it to EKS/EC2. It
cannot change the role's trust policy (no `iam:UpdateAssumeRolePolicy`) or act
as the role. The runner role itself matches the same prefix, which is part of
the escalation risk above. Moving human/bootstrap-owned names outside the
runner's prefix, or a permissions boundary, would close this.

### Low: policy attached directly to an IAM user (AWS-0143)

Trivy reports `AWS-0143` because the admin user's assume-role policy is
attached to the user, not through a group. Accepted, not suppressed: there is
one user and one permission, and a group would add a resource without
narrowing access. Revisit if a second human admin is added.

### Medium: scoped PassRole remains a powerful permission

Trivy reports `AWS-0342` for `iam:PassRole`. The code restricts it to project roles
and `eks.amazonaws.com` / `ec2.amazonaws.com` through `iam:PassedToService`.
The permission is needed for cluster and node roles, so it remains visible rather
than being suppressed. It does not resolve the IAM creation risk above.

### Medium: EKS API endpoint is reachable from the internet (one address)

`infra/cluster/eks.tf` keeps the public Kubernetes API endpoint on, limited by
`public_access_cidrs` to `admin_cidr`. `variables.tf` rejects anything that is
not a single `/32`. The private endpoint is also on, for nodes. Trivy reports
`AWS-0040` (public endpoint enabled) and `AWS-0041` (public CIDR allowed) for
any public endpoint, however narrow, so both are accepted with inline
`#trivy:ignore` comments next to the attributes, not a global ignore file.

Why accepted: kubectl from one admin machine needs it until there is a VPN,
bastion or in-VPC runner. Requests still need IAM authentication and an EKS
access entry. Limits: a shared or dynamic public IP widens who sits behind that
`/32`; GitHub-hosted runners are not in the range, so CI cannot reach the
Kubernetes API. Remove both ignores when the public endpoint is turned off.

`AWS-0039` (Secrets not envelope-encrypted with a customer KMS key) is **open,
not accepted**: it still fails the high/critical gate until a KMS key is added
or the decision to accept it is recorded here.

### Deployment compatibility is not proven yet

The repository does not contain a working EKS module. `ec2:RunInstances` is absent;
AWS documents a caller requirement when managed node groups tag instances through
launch templates. Multi-resource EC2 authorization, module-specific IAM actions,
key policies and tag propagation still need verification against the eventual
cluster configuration. Fix an AccessDenied with the smallest required change,
not a blanket administrator policy.

## Repository and CI controls

- Real tfvars, backend settings, Terraform state, plans, credentials and local
  scanner files are excluded from Git. Sanitized examples remain available.
- Provider version 5.100.0 and package checksums are recorded in the Terraform
  lock file. The provider's major version is constrained; upgrades need review.
- GitHub Actions use full commit SHAs and `contents: read`. Checkout does not
  persist credentials. No job receives AWS credentials or runs apply/destroy.
- Scanner releases are pinned and their archives are checked against SHA-256
  digests from the official release metadata before execution.
- Dependabot checks Actions and Terraform updates weekly. Scanner versions and
  checksum pins are reviewed manually when updated.
- CI checks Terraform formatting and validation, scans full Git history with
  Gitleaks, and rejects high/critical Trivy findings. Medium findings remain
  part of the review even though they do not fail the CI gate.

The backend example enables encryption and native S3 lockfiles. It is an example,
not proof that the existing state bucket has the required controls. GitHub branch
protection and required checks must also be configured in repository settings;
they are not enabled by committing this workflow.

## Local review: 2026-11-19

| Check | Result |
| --- | --- |
| Terraform formatting | Passed after formatting the bootstrap files |
| Terraform initialization | Backend disabled, provider lock file read-only, separate local data directory |
| Terraform validation | Bootstrap and cluster scaffold passed; no AWS plan or apply was performed |
| Gitleaks 8.30.1 | Working tree scan found no secrets after excluding generated tool files |
| Trivy 0.76.2 | Bootstrap: 50 successful checks, one medium AWS-0342 finding; no high/critical findings |
| Cluster scaffold | Configuration scan found no findings; it contains only provider/backend setup |
| actionlint 1.7.12 | Workflow syntax check passed |
| Manual IAM review | Open IAM and KMS risks documented above; these are not disproved by automated results |

The first Gitleaks run flagged sample strings in the downloaded scanner's own
README. `.gitleaks.toml` excludes only generated tool directories, provider
packages and local reports. It does not allowlist project source or credentials.
Raw reports stay local in `.reports/`; do not publish them without checking for
sensitive content. There was no Git history before this review; history scanning
is checked again after the individual file commits.

Trivy was run with sanitized example tfvars, not account credentials. Static
checks cannot resolve all live account values. No provider-binary vulnerability
audit, live AWS posture assessment, permissions simulation, backend bucket audit
or end-to-end apply/destroy test was performed.

## Reporting a problem

Do not paste credentials, tokens or state files into a public issue. Report a
suspected exposure privately to the repository owner through an established
private channel. Revoke or rotate exposed credentials first; deleting the file
or hiding it with .gitignore does not invalidate credentials already shared.

## References used during review

- [AWS EC2 actions, resources and condition keys](https://docs.aws.amazon.com/service-authorization/latest/reference/list_ec2.html)
- [AWS tagging during EC2 resource creation](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/supported-iam-actions-tagging.html)
- [AWS managed node group launch templates](https://docs.aws.amazon.com/eks/latest/userguide/launch-templates.html)
- [AWS KMS grant authorization](https://docs.aws.amazon.com/kms/latest/developerguide/grant-authorization.html)
- [Terraform S3 backend permissions and locking](https://developer.hashicorp.com/terraform/language/backend/s3)
- [Terraform policy attachment ownership](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy_attachment.html)
