variable "aws_region" {
  type        = string
  default     = "ap-northeast-1"
  description = "AWS region for deployment (Tokyo)"
}

variable "project_name" {
  type        = string
  default     = "cloudblitz-ai-cloudops"
  description = "Prefix for resource naming and tagging"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  type    = string
  default = "10.0.1.0/24"
}

variable "availability_zone" {
  type    = string
  default = "ap-northeast-1a"
}

variable "instance_type" {
  type        = string
  default     = "m7i-flex.large"
  description = "EC2 instance type for K3s node (2 vCPU, 8 GiB RAM)"
}

variable "key_name" {
  type        = string
  default     = "tokyo-ai-key"
  description = "Existing EC2 Key Pair name in Tokyo region"
}

variable "allowed_ssh_cidr" {
  type        = string
  default     = "0.0.0.0/0"
  description = "Restrict SSH to YOUR_IP/32 in production"
}

variable "jenkins_cidr" {
  type        = string
  default     = "54.250.8.186/32"
  description = "Jenkins server public IP allowed to access K3s API (6443)"
}
