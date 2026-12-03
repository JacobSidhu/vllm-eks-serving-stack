variable "account_id" {
  description = "AWS account this stack may run in."
  type        = string
}

variable "admin_cidr" {
  description = "Your public IP as /32, allowed to reach the EKS API and Grafana."
  type        = string
}