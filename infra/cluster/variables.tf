variable "account_id" {
  description = "AWS account this stack may run in."
  type        = string
}

variable "admin_cidr" {
  description = "Your public IP as /32, allowed to reach the EKS API and Grafana."
  type        = string

  // this is the only thing between the public EKS endpoint and the internet,
  // so reject anything wider than one address (e.g. a typo'd 0.0.0.0/0)
  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && endswith(var.admin_cidr, "/32")
    error_message = "admin_cidr must be a single IPv4 address as /32, e.g. 203.0.113.7/32."
  }
}

variable "eks_cluster_admin_role_arn" {
  description = "The ARN of the IAM role to use for EKS cluster administration."
  type        = string
}