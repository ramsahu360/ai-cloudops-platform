variable "project_name" { type = string }
variable "subnet_id" { type = string }
variable "security_group_id" { type = string }
variable "instance_profile_name" { type = string }
variable "instance_type" { type = string }
variable "key_name" { type = string }

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_instance" "cloudops_host" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = var.instance_profile_name
  key_name                    = var.key_name != "" ? var.key_name : null
  associate_public_ip_address = true

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = true
  }

  user_data = <<-USERDATA
              #!/bin/bash
              set -e
              apt-get update -y
              apt-get install -y curl git jq

              # Fetch EC2 Public IP via IMDSv2 for K3s TLS SAN
              for i in $(seq 1 15); do
                TOKEN=$(curl -sS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600" || true)
                PUBLIC_IP=$(curl -sS -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4 || true)
                if [ -n "$PUBLIC_IP" ]; then break; fi
                sleep 2
              done

              curl -sfL https://get.k3s.io | sh -s - --tls-san "$PUBLIC_IP" --write-kubeconfig-mode 644
              USERDATA

  tags = {
    Name      = "${var.project_name}-k3s-node"
    ManagedBy = "terraform"
    Project   = "CloudBlitz-AI-CloudOps"
  }
}

output "public_ip" { value = aws_instance.cloudops_host.public_ip }
output "private_ip" { value = aws_instance.cloudops_host.private_ip }
