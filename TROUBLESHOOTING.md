# Troubleshooting log

A record of problems I ran into while building this stack, what caused them,
and the changes I used to address them. Each entry includes a check so I can
confirm the fix instead of assuming it worked.

## Terraform version rejected during initialization

**Date:** 2026-11-19

**Status:** Version constraint updated; later commands moved past this error.

### What happened

I ran:

```powershell
terraform init --backend-config=backend.hcl
```

Terraform reported `Unsupported Terraform Core version`. My installed version
was 1.17.1, but `infra/bootstrap/terraform.tf` required `~> 1.5.0`.

### Why it happened

`~> 1.5.0` allows Terraform 1.5.x only. It does not allow every later 1.x release.

### What I changed

I changed the constraint in `infra/bootstrap/terraform.tf` to:

```hcl
required_version = ">= 1.5.0, < 2.0.0"
```

This removed the original 1.5.x-only restriction. During the security review,
the minimum was raised to 1.10.0 because the backend example uses S3 lockfiles.
The current requirement is `>= 1.10.0, < 2.0.0`.

### How to check

Run `terraform version`, then rerun the initialization command above. The Core
version error should be gone.

## Circular dependency when configuring the AWS provider

**Date:** 2026-11-19

**Status:** Provider region updated; the next plan reached credential loading.

### What happened

Terraform reported a cycle involving `local.aws`, `data.aws_region.current`,
`data.aws_caller_identity.current`, and the AWS provider.

### Why it happened

The provider used `local.aws.region`, which came from `data.aws_region.current`.
That data source needed the same provider to be configured first:

```text
AWS provider -> local.aws.region -> AWS region data source -> AWS provider
```

### What I changed

I set the provider's region directly in `infra/bootstrap/terraform.tf`:

```hcl
provider "aws" {
  region = "eu-west-2"
}
```

The provider no longer depends on those data sources. The current `locals.tf`
also sets its region to `eu-west-2` directly and keeps only the account lookup.

### How to check

Run `terraform plan` from `infra/bootstrap`. The dependency-cycle error should
be gone. A different error, such as missing credentials, is a separate issue.

## Terraform could not use credentials from aws login

**Date:** 2026-11-19

**Status:** Workaround documented; successful plan still needs confirmation.

### What happened

`aws login --profile bootstrap-runner` succeeded. I selected that profile in
PowerShell and ran `terraform plan`, but Terraform reported:

```text
No valid credential sources found
failed to refresh cached credentials, no EC2 IMDS role found
```

The error also mentioned `169.254.169.254`, the EC2 instance metadata endpoint.

### Why it happened

The locked AWS provider version was 5.100.0. It could not directly use the
console login credentials created by `aws login`. After finding no usable
credentials, it tried EC2 instance metadata as a fallback.

### Fix to try

Keep `bootstrap-runner` as the login profile. Create a separate profile that
uses the AWS CLI to supply credentials to Terraform:

```powershell
aws configure set credential_process "aws configure export-credentials --profile bootstrap-runner --format process" --profile bootstrap-terraform
aws configure set region eu-west-2 --profile bootstrap-terraform

$env:AWS_PROFILE = "bootstrap-terraform"
terraform plan
```

Run these commands in the same PowerShell session used for Terraform. The two
profile names must stay different so the credential process does not call itself.

When the login session expires, sign in again using the original profile:

```powershell
aws login --profile bootstrap-runner
```

### How to check

```powershell
aws sts get-caller-identity --profile bootstrap-terraform
terraform plan
```

Confirm that the identity is the intended bootstrap user and that Terraform
moves past credential loading. Update this entry once that succeeds.

Reference: [AWS CLI login and sharing credentials with older tools](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html).

## Backend-free initialization still asked for AWS credentials

**Date:** 2026-11-19

**Status:** Encountered during local security validation; isolated validation used instead.

### What happened

`terraform init -backend=false -input=false -lockfile=readonly` encountered an
expired AWS login session in a checkout with previously initialized S3 backend
metadata. Backend-free checks should not need an authenticated AWS session.

### What I changed

I used a separate Terraform data directory for validation. From the repo root:

```powershell
$env:TF_DATA_DIR = Join-Path (Get-Location).Path ".tools/terraform-validation"
terraform -chdir=infra/bootstrap init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra/bootstrap validate
```

This avoids reusing the checkout's existing backend metadata without deleting it.
Run `Remove-Item Env:TF_DATA_DIR` before returning to normal S3-backed operations.
This is a validation workaround, not a renewal of the expired AWS login session.

## Template for the next problem

Copy this section when something new comes up. Keep credentials and tokens out
of the log.

### Short description of the problem

**Date:** YYYY-MM-DD

**Status:** Investigating / Fix applied / Verified

**What I was trying to do:**

Describe the task and the directory where I ran the command.

**Command and error:**

```text
Paste the command and relevant error here, with sensitive values removed.
```

**Why it happened:**

Explain the cause. If it is still a guess, say what needs checking.

**What I changed:**

Record the file, setting, or command that addressed it.

**How I checked the fix:**

Record the verification command and what actually happened.

**What to remember next time:**

Add a short note or a link to the relevant documentation.
