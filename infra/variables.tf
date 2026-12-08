variable "region" {
  description = "AWS region (Paris)"
  type        = string
  default     = "eu-west-3"
}

variable "instance_type" {
  description = "EC2 size: free-plan eligible, 2 GB RAM for k3s"
  type        = string
  default     = "t3.small"
}

variable "my_ip" {
  description = "46.19.108.196/32"
  type        = string
}

variable "public_key_path" {
  description = "Path to the SSH public key"
  type        = string
  default     = "~/.ssh/voting-app.pub"
}

variable "github_repo" {
  description = "GitHub repo allowed to deploy (owner/name, exact casing)"
  type        = string
  default     = "777Youness/voting-app-devops"
}