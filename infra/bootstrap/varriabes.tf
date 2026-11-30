variable "account_id" {
  description = "AWS Account number using for this project"
  type        = string
}

variable "bucket_name" {
  description = "Existing S3 bucket used to store Terraform state in eu-west-2."
  type        = string
}

variable "bootstrap_runner" {
  description = "Existing same-account IAM user allowed to assume the cluster runner role (name only, without a path)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_+=,.@-]{1,64}$", var.bootstrap_runner))
    error_message = "Supply an IAM user name, not an ARN or a path."
  }
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repo allowed to assume the cluster runner role."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name only (without the owner) allowed to assume the cluster runner role."
  type        = string
}
