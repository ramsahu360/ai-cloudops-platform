# CloudBlitz AI CloudOps Platform — Full End-to-End Deployment Guide

Complete zero-to-live documentation for deploying **`ramsahu360/ai-cloudops-platform`** on **AWS Tokyo (`ap-northeast-1`)** using **`m7i-flex.large`** EC2 servers, **Git**, **Docker & Docker Hub (`ramsahu360`)**, **Terraform**, **K3s (Kubernetes)**, **PostgreSQL 16**, **Prometheus**, **Grafana**, and **Jenkins CI/CD**.

> **Tested Environment:** Ubuntu Server 24.04 LTS • AWS Region `ap-northeast-1` (Tokyo) • 2× `m7i-flex.large` (2 vCPU, 8 GiB RAM) • K3s `v1.37.4+k3s1` • Jenkins `2.580.3` (Build #3: **ALL 6 stages GREEN in ~3m 32s**).

---

## 1. Architecture Overview

```text
GitHub (ramsahu360/ai-cloudops-platform)
   │
   ▼
Server 1: jenkins-server (m7i-flex.large, 30 GiB gp3, Ubuntu 24.04)
   ├── Jenkins 2.580.3 LTS (:8080) + OpenJDK 21
   ├── Docker 29.1.3   ──► Docker Hub (ramsahu360/cloudops-*:v1, :latest)
   ├── Terraform v1.17.3 ──► Provisions VPC, Subnet, IGW, RT, SG, IAM, Server 2 (K3s)
   └── kubectl v1.38.0   ──► Deploys & verifies on K3s API (:6443)
   │
   ▼
Server 2: cloudblitz-ai-cloudops-k3s-node (m7i-flex.large, 30 GiB gp3, Ubuntu 24.04)
   └── K3s v1.37.4+k3s1 (Namespace: cloudops)
       ├── frontend (React 18 + Nginx)      ── NodePort :30080 (proxies /api/ → api-gateway:8000)
       ├── api-gateway (FastAPI)            ── ClusterIP :8000
       ├── auth-service (FastAPI)           ── ClusterIP :8001
       ├── resource-collector (FastAPI)     ── ClusterIP :8002
       ├── cost-analysis (FastAPI)          ── ClusterIP :8003
       ├── ai-intelligence (FastAPI)        ── ClusterIP :8004 (AI_PROVIDER=rule_based)
       ├── monitoring-alerts (FastAPI)      ── ClusterIP :8005
       ├── reporting-service (FastAPI)      ── ClusterIP :8006
       ├── postgres (postgres:16-alpine)    ── ClusterIP :5432 + 5Gi PVC (local-path)
       ├── db-seed (Job, one-time)          ── Seeds roles, demo users, 10 sample resources
       ├── prometheus (v2.55.1)             ── NodePort :30090
       └── grafana (11.4.0)                 ── NodePort :30030
```

### AWS Resources Used (Why No EKS / RDS / NAT Gateway)
- **Region / AZ:** `ap-northeast-1` / `ap-northeast-1a` (Tokyo)
- **Server 1 (Manual):** `jenkins-server` (`m7i-flex.large`, `30 GiB gp3`)
- **Server 2 (Terraform):** `cloudblitz-ai-cloudops-k3s-node` (`m7i-flex.large`, `30 GiB gp3` encrypted)
- **Key Pair:** `tokyo-ai-key`
- **Networking (Terraform):** VPC `10.0.0.0/16`, Public Subnet `10.0.1.0/24`, Internet Gateway, Public Route Table
- **IAM (Terraform):** Least-privilege read-only role `cloudblitz-ai-cloudops-readonly-role` (`ec2:Describe*`, `cloudwatch:*`)
- **Avoided for cost control:** EKS (~$73/mo control plane), NAT Gateway (~$32/mo), managed RDS

---

## 2. Repository Layout (Created & Updated Files)

```text
ai-cloudops-platform/
├── .dockerignore                         # CREATED
├── Jenkinsfile                           # CREATED
├── deployment-readme.md                  # CREATED (this file)
├── terraform/
│   ├── main.tf                           # UPDATED
│   ├── variables.tf                      # UPDATED
│   ├── outputs.tf                        # UPDATED
│   ├── terraform.tfvars                  # CREATED LOCALLY (gitignored!)
│   └── modules/
│       ├── networking/main.tf            # EXISTING
│       ├── iam/main.tf                   # EXISTING
│       ├── security-groups/main.tf       # UPDATED
│       └── ec2/main.tf                   # UPDATED
├── k8s/                                  # CREATED
│   ├── 00-namespace.yaml
│   ├── 01-configmap.yaml
│   ├── 02-postgres.yaml
│   ├── 03-db-seed-job.yaml
│   ├── 04-backend.yaml
│   ├── 05-frontend.yaml
│   └── 06-monitoring.yaml
├── backend/                              # EXISTING (7 FastAPI services + common/)
├── frontend/                             # EXISTING (React 18 + Vite + Nginx)
├── database/                             # EXISTING (schema.sql + seed/seed_data.py)
├── docker/nginx.conf                     # EXISTING (proxies /api/ -> api-gateway:8000)
└── monitoring/                           # EXISTING (Prometheus & Grafana configs)
```

---

## 3. Step 1 — Launch Server 1 (`jenkins-server`) & SSH

In **AWS Console → EC2 (`ap-northeast-1`) → Launch Instance**:
- **Name:** `jenkins-server`
- **AMI:** Ubuntu Server 24.04 LTS (HVM), `64-bit (x86)`
- **Instance type:** `m7i-flex.large` (2 vCPU, 8 GiB RAM)
- **Key pair:** `tokyo-ai-key`
- **Storage:** `30 GiB gp3`
- **Security Group (`jenkins-server-sg`) Inbound Rules:**
  - `SSH` (`22/tcp`) → `My IP`
  - `Custom TCP` (`8080/tcp`) → `My IP` (Jenkins UI)

Connect via SSH:
```bash
chmod 400 tokyo-ai-key.pem
ssh -i tokyo-ai-key.pem ubuntu@<JENKINS_PUBLIC_IP>
```

---

## 4. Step 2 — Install Tools, Permissions, Git Clone & Jenkins Unlock

```bash
sudo apt-get update -y && sudo apt-get upgrade -y
sudo apt-get install -y git curl unzip ca-certificates gnupg lsb-release fontconfig openjdk-21-jre docker.io

# Docker + user permissions
sudo systemctl enable --now docker
sudo usermod -aG docker ubuntu

# Jenkins LTS (official 2026 signing key)
curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key | sudo tee /usr/share/keyrings/jenkins-keyring.asc > /dev/null
echo "deb [signed-by=/usr/share/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" | sudo tee /etc/apt/sources.list.d/jenkins.list > /dev/null
sudo apt-get update -y && sudo apt-get install -y jenkins

# Add jenkins user to docker group & restart
sudo usermod -aG docker jenkins
sudo systemctl enable --now jenkins
sudo systemctl restart jenkins

# Terraform (HashiCorp official repo)
curl -fsSL https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update -y && sudo apt-get install -y terraform

# kubectl
curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
rm -f kubectl

# AWS CLI v2
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip -q awscliv2.zip && sudo ./aws/install && rm -rf aws awscliv2.zip
```

Configure AWS CLI & verify versions:
```bash
aws configure   # region: ap-northeast-1, output: json
aws sts get-caller-identity

git --version            # 2.53.0
docker --version         # 29.1.3
java -version            # OpenJDK 21
jenkins --version        # 2.580.3
terraform -version       # v1.17.3
kubectl version --client # v1.38.0
aws --version            # 2.44.8
sudo systemctl status jenkins --no-pager
```

Create directory & clone repository:
```bash
mkdir -p ~/projects && cd ~/projects
git clone https://github.com/ramsahu360/ai-cloudops-platform.git
cd ai-cloudops-platform
ls -la
```

Unlock Jenkins at **`http://<JENKINS_PUBLIC_IP>:8080`** (explicit `http://`):
```bash
sudo cat /var/lib/jenkins/secrets/initialAdminPassword
```
Choose **Install suggested plugins**, create Admin user (ensure no trailing/leading spaces in Email field), then **Save and Finish**.

---

## 5. Step 3 — Terraform Files (Updated) & Provision K3s Node

### `terraform/variables.tf`
```hcl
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
  default     = "<JENKINS_PUBLIC_IP>/32"
  description = "Jenkins server public IP allowed to access K3s API (6443)"
}
```

### `terraform/main.tf`
```hcl
terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

module "networking" {
  source             = "./modules/networking"
  project_name       = var.project_name
  vpc_cidr           = var.vpc_cidr
  public_subnet_cidr = var.public_subnet_cidr
  availability_zone  = var.availability_zone
}

module "security_groups" {
  source           = "./modules/security-groups"
  project_name     = var.project_name
  vpc_id           = module.networking.vpc_id
  allowed_ssh_cidr = var.allowed_ssh_cidr
  jenkins_cidr     = var.jenkins_cidr
}

module "iam" {
  source       = "./modules/iam"
  project_name = var.project_name
}

module "ec2" {
  source                = "./modules/ec2"
  project_name          = var.project_name
  subnet_id             = module.networking.public_subnet_id
  security_group_id     = module.security_groups.app_sg_id
  instance_profile_name = module.iam.instance_profile_name
  instance_type         = var.instance_type
  key_name              = var.key_name
}
```

### `terraform/modules/security-groups/main.tf`
```hcl
variable "project_name" { type = string }
variable "vpc_id" { type = string }
variable "allowed_ssh_cidr" { type = string }
variable "jenkins_cidr" { type = string }

resource "aws_security_group" "app" {
  name        = "${var.project_name}-k3s-sg"
  description = "Security Group for K3s Kubernetes Node (CloudBlitz AI CloudOps)"
  vpc_id      = var.vpc_id

  ingress {
    description = "Internal cluster traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }

  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  ingress {
    description = "K3s API from Jenkins server only"
    from_port   = 6443
    to_port     = 6443
    protocol    = "tcp"
    cidr_blocks = [var.jenkins_cidr]
  }

  ingress {
    description = "Frontend NodePort (Nginx + React)"
    from_port   = 30080
    to_port     = 30080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Prometheus NodePort"
    from_port   = 30090
    to_port     = 30090
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Grafana NodePort"
    from_port   = 30030
    to_port     = 30030
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-k3s-sg", ManagedBy = "terraform" }
}

output "app_sg_id" { value = aws_security_group.app.id }
```

### `terraform/modules/ec2/main.tf`
```hcl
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
```

### `terraform/outputs.tf`
```hcl
output "vpc_id" { value = module.networking.vpc_id }
output "public_subnet_id" { value = module.networking.public_subnet_id }
output "k3s_public_ip" { value = module.ec2.public_ip }
output "frontend_url" { value = "http://${module.ec2.public_ip}:30080" }
output "prometheus_url" { value = "http://${module.ec2.public_ip}:30090" }
output "grafana_url" { value = "http://${module.ec2.public_ip}:30030" }
output "iam_role_arn" { value = module.iam.role_arn }
```

### `terraform/terraform.tfvars` (Local only — gitignored)
```hcl
aws_region        = "ap-northeast-1"
availability_zone = "ap-northeast-1a"
project_name      = "cloudblitz-ai-cloudops"
instance_type     = "m7i-flex.large"
key_name          = "tokyo-ai-key"
allowed_ssh_cidr  = "YOUR_PUBLIC_IP/32"
jenkins_cidr      = "<JENKINS_PUBLIC_IP>/32"
```

### Run Terraform
```bash
cd ~/projects/ai-cloudops-platform/terraform
terraform init
terraform validate
terraform plan
terraform apply -auto-approve
```
**Result:** `Apply complete! Resources: 10 added, 0 changed, 0 destroyed.`

---

## 6. Step 4 — Verify K3s & Configure `kubeconfig` Permissions

**On Server 2 (K3s node):**
```bash
ssh -i tokyo-ai-key.pem ubuntu@<K3S_PUBLIC_IP>
sudo kubectl get nodes -o wide
sudo sed "s/127.0.0.1/<K3S_PUBLIC_IP>/g" /etc/rancher/k3s/k3s.yaml > /tmp/kubeconfig
```

**Copy via `scp` (prevents base64 corruption):**
```bash
scp -i tokyo-ai-key.pem ubuntu@<K3S_PUBLIC_IP>:/tmp/kubeconfig ./kubeconfig
scp -i tokyo-ai-key.pem ./kubeconfig ubuntu@<JENKINS_PUBLIC_IP>:/home/ubuntu/kubeconfig
```

**On Server 1 (`jenkins-server`) — permissions (`chmod 600`, owner `jenkins:jenkins`):**
```bash
mkdir -p ~/.kube
mv ~/kubeconfig ~/.kube/config
chmod 600 ~/.kube/config

sudo mkdir -p /var/lib/jenkins/.kube
sudo cp ~/.kube/config /var/lib/jenkins/.kube/config
sudo chown -R jenkins:jenkins /var/lib/jenkins/.kube
sudo chmod 600 /var/lib/jenkins/.kube/config

kubectl get nodes -o wide
```

> **Production Security Note:** Keep CA validation enabled via `certificate-authority-data` (do not rely on `insecure-skip-tls-verify=true` in production).

---

## 7. Step 5 — `.dockerignore`, Docker Hub Build & Push (8 Images)

### `.dockerignore` (Created at repo root — cuts context from 707 MB → <5 MB)
```text
.git
.terraform
terraform
node_modules
frontend/node_modules
__pycache__
*.db
.env
```

### Login & Build/Push All 8 Images
Create a **Read & Write** Personal Access Token on Docker Hub (`https://app.docker.com/settings/personal-access-tokens`):
```bash
docker login -u ramsahu360

(
  set -e
  cd ~/projects/ai-cloudops-platform
  DC="sudo docker --config /home/ubuntu/.docker"   # or plain "docker" after fresh SSH login
  USER=ramsahu360
  TAG=v1

  for svc in api-gateway auth-service resource-collector cost-analysis ai-intelligence monitoring-alerts reporting-service; do
    $DC build -f backend/$svc/Dockerfile -t $USER/cloudops-$svc:$TAG -t $USER/cloudops-$svc:latest .
    $DC push $USER/cloudops-$svc:$TAG
    $DC push $USER/cloudops-$svc:latest
  done

  $DC build -f frontend/Dockerfile --build-arg VITE_API_BASE_URL=/api/v1 -t $USER/cloudops-frontend:$TAG -t $USER/cloudops-frontend:latest .
  $DC push $USER/cloudops-frontend:$TAG
  $DC push $USER/cloudops-frontend:latest
  echo "ALL 8 IMAGES PUSHED!"
)
```

> **Important Build Notes:**
> - Build context must be **repo root (`.`)** for every Dockerfile.
> - Frontend **must** pass `--build-arg VITE_API_BASE_URL=/api/v1` so Nginx proxies `/api/` to `http://api-gateway:8000`.

---

## 8. Step 6 — Kubernetes Manifests (`k8s/`) & Deployment

### `k8s/00-namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: cloudops
```

### `k8s/01-configmap.yaml`
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: cloudops-config
  namespace: cloudops
data:
  APP_ENV: "production"
  APP_MODE: "aws_deployment"
  DEMO_MODE: "true"
  AWS_INTEGRATION_ENABLED: "false"
  AWS_REGION: "ap-northeast-1"
  AI_PROVIDER: "rule_based"
  CPU_ALERT_THRESHOLD: "80.0"
  MEMORY_ALERT_THRESHOLD: "85.0"
  DISK_ALERT_THRESHOLD: "85.0"
  IDLE_CPU_THRESHOLD: "10.0"
  CORS_ORIGINS: "http://<K3S_PUBLIC_IP>:30080,http://localhost:3000"
  AUTH_SERVICE_URL: "http://auth-service:8001"
  RESOURCE_COLLECTOR_URL: "http://resource-collector:8002"
  COST_ANALYSIS_URL: "http://cost-analysis:8003"
  AI_INTELLIGENCE_URL: "http://ai-intelligence:8004"
  MONITORING_ALERTS_URL: "http://monitoring-alerts:8005"
  REPORTING_SERVICE_URL: "http://reporting-service:8006"
```

### `k8s/02-postgres.yaml`
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: postgres-pvc, namespace: cloudops }
spec:
  accessModes: [ReadWriteOnce]
  resources: { requests: { storage: 5Gi } }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: postgres, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: postgres } }
  template:
    metadata: { labels: { app: postgres } }
    spec:
      containers:
        - name: postgres
          image: postgres:16-alpine
          ports: [{ containerPort: 5432 }]
          env:
            - name: POSTGRES_USER
              valueFrom: { secretKeyRef: { name: cloudops-secrets, key: POSTGRES_USER } }
            - name: POSTGRES_PASSWORD
              valueFrom: { secretKeyRef: { name: cloudops-secrets, key: POSTGRES_PASSWORD } }
            - name: POSTGRES_DB
              valueFrom: { secretKeyRef: { name: cloudops-secrets, key: POSTGRES_DB } }
          volumeMounts:
            - { name: pgdata, mountPath: /var/lib/postgresql/data, subPath: postgres }
            - { name: init-sql, mountPath: /docker-entrypoint-initdb.d, readOnly: true }
          readinessProbe:
            exec: { command: ["sh", "-c", "pg_isready -U $POSTGRES_USER -d $POSTGRES_DB"] }
            initialDelaySeconds: 5
            periodSeconds: 5
          resources:
            requests: { cpu: 100m, memory: 256Mi }
            limits: { cpu: 500m, memory: 512Mi }
      volumes:
        - { name: pgdata, persistentVolumeClaim: { claimName: postgres-pvc } }
        - { name: init-sql, configMap: { name: postgres-init-sql } }
---
apiVersion: v1
kind: Service
metadata: { name: postgres, namespace: cloudops }
spec:
  selector: { app: postgres }
  ports: [{ port: 5432, targetPort: 5432 }]
```

### `k8s/03-db-seed-job.yaml`
```yaml
apiVersion: batch/v1
kind: Job
metadata: { name: db-seed, namespace: cloudops }
spec:
  backoffLimit: 3
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: seed
          image: ramsahu360/cloudops-auth-service:latest
          imagePullPolicy: Always
          command: ["python", "/app/seed/seed_data.py"]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          volumeMounts:
            - { name: seed-script, mountPath: /app/seed, readOnly: true }
      volumes:
        - { name: seed-script, configMap: { name: seed-script } }
```

### `k8s/04-backend.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata: { name: auth-service, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: auth-service } }
  template:
    metadata: { labels: { app: auth-service } }
    spec:
      containers:
        - name: auth-service
          image: ramsahu360/cloudops-auth-service:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8001 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8001 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: auth-service, namespace: cloudops }
spec: { selector: { app: auth-service }, ports: [{ port: 8001, targetPort: 8001 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: resource-collector, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: resource-collector } }
  template:
    metadata: { labels: { app: resource-collector } }
    spec:
      containers:
        - name: resource-collector
          image: ramsahu360/cloudops-resource-collector:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8002 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8002 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: resource-collector, namespace: cloudops }
spec: { selector: { app: resource-collector }, ports: [{ port: 8002, targetPort: 8002 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: cost-analysis, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: cost-analysis } }
  template:
    metadata: { labels: { app: cost-analysis } }
    spec:
      containers:
        - name: cost-analysis
          image: ramsahu360/cloudops-cost-analysis:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8003 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8003 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: cost-analysis, namespace: cloudops }
spec: { selector: { app: cost-analysis }, ports: [{ port: 8003, targetPort: 8003 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: ai-intelligence, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: ai-intelligence } }
  template:
    metadata: { labels: { app: ai-intelligence } }
    spec:
      containers:
        - name: ai-intelligence
          image: ramsahu360/cloudops-ai-intelligence:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8004 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8004 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: ai-intelligence, namespace: cloudops }
spec: { selector: { app: ai-intelligence }, ports: [{ port: 8004, targetPort: 8004 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: monitoring-alerts, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: monitoring-alerts } }
  template:
    metadata: { labels: { app: monitoring-alerts } }
    spec:
      containers:
        - name: monitoring-alerts
          image: ramsahu360/cloudops-monitoring-alerts:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8005 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8005 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: monitoring-alerts, namespace: cloudops }
spec: { selector: { app: monitoring-alerts }, ports: [{ port: 8005, targetPort: 8005 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: reporting-service, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: reporting-service } }
  template:
    metadata: { labels: { app: reporting-service } }
    spec:
      containers:
        - name: reporting-service
          image: ramsahu360/cloudops-reporting-service:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8006 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8006 }, initialDelaySeconds: 8, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: reporting-service, namespace: cloudops }
spec: { selector: { app: reporting-service }, ports: [{ port: 8006, targetPort: 8006 }] }
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: api-gateway, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: api-gateway } }
  template:
    metadata: { labels: { app: api-gateway } }
    spec:
      containers:
        - name: api-gateway
          image: ramsahu360/cloudops-api-gateway:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 8000 }]
          envFrom:
            - configMapRef: { name: cloudops-config }
            - secretRef: { name: cloudops-secrets }
          readinessProbe: { httpGet: { path: /health, port: 8000 }, initialDelaySeconds: 10, periodSeconds: 10 }
          resources: { requests: { cpu: 50m, memory: 128Mi }, limits: { cpu: 400m, memory: 384Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: api-gateway, namespace: cloudops }
spec: { selector: { app: api-gateway }, ports: [{ port: 8000, targetPort: 8000 }] }
```

### `k8s/05-frontend.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata: { name: frontend, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: frontend } }
  template:
    metadata: { labels: { app: frontend } }
    spec:
      containers:
        - name: frontend
          image: ramsahu360/cloudops-frontend:latest
          imagePullPolicy: Always
          ports: [{ containerPort: 80 }]
          resources: { requests: { cpu: 30m, memory: 64Mi }, limits: { cpu: 200m, memory: 128Mi } }
---
apiVersion: v1
kind: Service
metadata: { name: frontend, namespace: cloudops }
spec:
  type: NodePort
  selector: { app: frontend }
  ports: [{ port: 80, targetPort: 80, nodePort: 30080 }]
```

### `k8s/06-monitoring.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata: { name: prometheus, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: prometheus } }
  template:
    metadata: { labels: { app: prometheus } }
    spec:
      containers:
        - name: prometheus
          image: prom/prometheus:v2.55.1
          ports: [{ containerPort: 9090 }]
          volumeMounts:
            - { name: config, mountPath: /etc/prometheus/prometheus.yml, subPath: prometheus.yml }
            - { name: data, mountPath: /prometheus }
          resources: { requests: { cpu: 50m, memory: 192Mi }, limits: { cpu: 400m, memory: 512Mi } }
      volumes:
        - { name: config, configMap: { name: prometheus-config } }
        - { name: data, emptyDir: {} }
---
apiVersion: v1
kind: Service
metadata: { name: prometheus, namespace: cloudops }
spec:
  type: NodePort
  selector: { app: prometheus }
  ports: [{ port: 9090, targetPort: 9090, nodePort: 30090 }]
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: grafana, namespace: cloudops }
spec:
  replicas: 1
  selector: { matchLabels: { app: grafana } }
  template:
    metadata: { labels: { app: grafana } }
    spec:
      containers:
        - name: grafana
          image: grafana/grafana:11.4.0
          ports: [{ containerPort: 3000 }]
          env:
            - name: GF_SECURITY_ADMIN_USER
              valueFrom: { secretKeyRef: { name: cloudops-secrets, key: GRAFANA_ADMIN_USER } }
            - name: GF_SECURITY_ADMIN_PASSWORD
              valueFrom: { secretKeyRef: { name: cloudops-secrets, key: GRAFANA_ADMIN_PASSWORD } }
          volumeMounts:
            - { name: datasources, mountPath: /etc/grafana/provisioning/datasources }
            - { name: dashboard-provider, mountPath: /etc/grafana/provisioning/dashboards }
            - { name: dashboards, mountPath: /var/lib/grafana/dashboards }
            - { name: data, mountPath: /var/lib/grafana }
          resources: { requests: { cpu: 50m, memory: 192Mi }, limits: { cpu: 400m, memory: 512Mi } }
      volumes:
        - { name: datasources, configMap: { name: grafana-datasource } }
        - { name: dashboard-provider, configMap: { name: grafana-dashboard-provider } }
        - { name: dashboards, configMap: { name: grafana-dashboards } }
        - { name: data, emptyDir: {} }
---
apiVersion: v1
kind: Service
metadata: { name: grafana, namespace: cloudops }
spec:
  type: NodePort
  selector: { app: grafana }
  ports: [{ port: 3000, targetPort: 3000, nodePort: 30030 }]
```

### Apply Sequence (Secrets → ConfigMaps → Postgres → Seed → App → Monitoring)
```bash
cd ~/projects/ai-cloudops-platform

kubectl apply -f k8s/00-namespace.yaml -f k8s/01-configmap.yaml

PG_PASS=$(openssl rand -hex 16)
JWT_KEY=$(openssl rand -hex 32)
GRAF_PASS=$(openssl rand -hex 10)
echo "SAVE -> Grafana admin / $GRAF_PASS"

kubectl create secret generic cloudops-secrets -n cloudops \
  --from-literal=POSTGRES_USER=cloudops \
  --from-literal=POSTGRES_PASSWORD="$PG_PASS" \
  --from-literal=POSTGRES_DB=ai_cloudops \
  --from-literal=DATABASE_URL="postgresql+psycopg2://cloudops:${PG_PASS}@postgres:5432/ai_cloudops" \
  --from-literal=JWT_SECRET_KEY="$JWT_KEY" \
  --from-literal=GRAFANA_ADMIN_USER=admin \
  --from-literal=GRAFANA_ADMIN_PASSWORD="$GRAF_PASS" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create configmap postgres-init-sql -n cloudops --from-file=01-schema.sql=database/schema.sql --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap seed-script -n cloudops --from-file=seed_data.py=database/seed/seed_data.py --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap prometheus-config -n cloudops --from-file=prometheus.yml=monitoring/prometheus/prometheus.yml --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap grafana-datasource -n cloudops --from-file=prometheus.yml=monitoring/grafana/provisioning/datasources/prometheus.yml --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap grafana-dashboard-provider -n cloudops --from-file=dashboard.yml=monitoring/grafana/provisioning/dashboards/dashboard.yml --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap grafana-dashboards -n cloudops --from-file=cloudops_overview.json=monitoring/grafana/dashboards/cloudops_overview.json --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f k8s/02-postgres.yaml
kubectl rollout status deploy/postgres -n cloudops --timeout=120s

kubectl delete job db-seed -n cloudops --ignore-not-found
kubectl apply -f k8s/03-db-seed-job.yaml
kubectl wait --for=condition=complete job/db-seed -n cloudops --timeout=120s

kubectl apply -f k8s/04-backend.yaml -f k8s/05-frontend.yaml -f k8s/06-monitoring.yaml
kubectl get pods,svc,pvc -n cloudops
```

---

## 9. Step 7 — `Jenkinsfile` & Jenkins CI/CD Setup

### `Jenkinsfile` (Repo root)
```groovy
pipeline {
  agent any

  environment {
    DOCKERHUB_USER = 'ramsahu360'
    K8S_NAMESPACE  = 'cloudops'
    IMAGE_TAG      = "${env.BUILD_NUMBER}"
    KUBECONFIG     = '/var/lib/jenkins/.kube/config'
  }

  stages {
    stage('Checkout') {
      steps { checkout scm }
    }

    stage('Docker Build & Push') {
      steps {
        withCredentials([usernamePassword(
          credentialsId: 'dockerhub-creds',
          usernameVariable: 'DH_USER',
          passwordVariable: 'DH_PASS'
        )]) {
          sh '''
            set -e
            echo "$DH_PASS" | docker login -u "$DH_USER" --password-stdin
            for svc in api-gateway auth-service resource-collector cost-analysis ai-intelligence monitoring-alerts reporting-service; do
              docker build -f backend/$svc/Dockerfile -t $DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG -t $DOCKERHUB_USER/cloudops-$svc:latest .
              docker push $DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG
              docker push $DOCKERHUB_USER/cloudops-$svc:latest
            done
            docker build -f frontend/Dockerfile --build-arg VITE_API_BASE_URL=/api/v1 -t $DOCKERHUB_USER/cloudops-frontend:$IMAGE_TAG -t $DOCKERHUB_USER/cloudops-frontend:latest .
            docker push $DOCKERHUB_USER/cloudops-frontend:$IMAGE_TAG
            docker push $DOCKERHUB_USER/cloudops-frontend:latest
          '''
        }
      }
    }

    stage('Deploy to K3s') {
      steps {
        sh '''
          set -e
          for svc in api-gateway auth-service resource-collector cost-analysis ai-intelligence monitoring-alerts reporting-service frontend; do
            kubectl set image deployment/$svc $svc=$DOCKERHUB_USER/cloudops-$svc:$IMAGE_TAG -n $K8S_NAMESPACE
          done
          kubectl rollout status deployment/api-gateway deployment/frontend -n $K8S_NAMESPACE --timeout=120s
        '''
      }
    }

    stage('Verify') {
      steps {
        sh 'kubectl get pods,svc -n $K8S_NAMESPACE && curl -sf http://<K3S_PUBLIC_IP>:30080/health'
      }
    }
  }

  post {
    always { sh 'docker logout || true' }
  }
}
```

### Jenkins UI Setup
1. **Manage Jenkins → Credentials → System → Global → Add Credentials**
   - Kind: `Username with password`
   - ID: `dockerhub-creds`
   - Username: `ramsahu360`
   - Password: Docker Hub **Read & Write** PAT
2. **New Item → Pipeline** (`cloudops-cicd`)
   - Definition: `Pipeline script from SCM` → **Git**
   - Repo URL: `https://github.com/ramsahu360/ai-cloudops-platform.git`
   - Branch: `*/main` | Script Path: `Jenkinsfile`
3. Click **Build Now**.

**Verified Build #3 Stage Times:** Checkout SCM (`873ms`) • Checkout (`547ms`) • Docker Build & Push (`3m 4s`) • Deploy to K3s (`19s`) • Verify (`597ms`) • Post Actions (`352ms`).

---

## 10. Step 8 — Access URLs, Credentials & Testing

| Service | URL | Login |
|---|---|---|
| **Frontend App** | `http://<K3S_PUBLIC_IP>:30080` | `admin@cloudblitz.io` / `Admin@123` |
| **Engineer Demo** | `http://<K3S_PUBLIC_IP>:30080` | `engineer@cloudblitz.io` / `Engineer@123` |
| **Student/Viewer Demo** | `http://<K3S_PUBLIC_IP>:30080` | `student@cloudblitz.io` / `Student@123` |
| **API Gateway Health** | `http://<K3S_PUBLIC_IP>:30080/health` | Public JSON health check |
| **Prometheus** | `http://<K3S_PUBLIC_IP>:30090` | **Status → Targets** |
| **Grafana** | `http://<K3S_PUBLIC_IP>:30030` | `admin` / see command below |
| **Jenkins** | `http://<JENKINS_PUBLIC_IP>:8080` | Jenkins admin user |

```bash
# Get Grafana password from K8s Secret
kubectl get secret cloudops-secrets -n cloudops -o jsonpath='{.data.GRAFANA_ADMIN_PASSWORD}' | base64 -d; echo ""

# Check pods, services & PVC
kubectl get pods,svc,pvc -n cloudops

# Check API health & logs
curl -s http://<K3S_PUBLIC_IP>:30080/health
kubectl logs -n cloudops deploy/api-gateway --tail=50
kubectl logs -n cloudops job/db-seed

# Optional: Run backend unit tests locally
pip install pytest fastapi httpx sqlalchemy pydantic "pydantic[email]" PyJWT bcrypt prometheus-client python-dotenv
DATABASE_URL=sqlite:///./test_cloudops.db PYTHONPATH=backend pytest tests/ -v
```

---

## 11. Troubleshooting (Actual Issues Encountered & Resolved)

| Issue | Cause | Fix |
|---|---|---|
| Jenkins `:8080` unreachable | `https://` auto-redirect or SG rule | Use explicit `http://` + verify TCP `8080` Inbound rule on attached SG |
| Jenkins `Invalid e-mail address` | Leading/trailing whitespace | Clear field and retype email cleanly |
| `kubectl` hit Jenkins (`:8080`) | Missing `~/.kube/config` defaults to `localhost:8080` | Copy K3s kubeconfig (with public IP) to `~/.kube/config` & `/var/lib/jenkins/.kube/config` |
| `No resources found in default namespace` | App runs in `cloudops` namespace | Pass `-n cloudops` (`kubectl get po,svc,pvc -n cloudops`) |
| `x509: certificate signed by unknown authority` | CA base64 mismatch during manual copy | Transfer `/tmp/kubeconfig` via `scp` |
| `Sending build context 707.7MB` | `.terraform/` sent to Docker daemon | Add `.dockerignore` excluding `.terraform`, `.git`, `node_modules` |
| `permission denied /var/run/docker.sock` | `exit 1` closed `newgrp docker` shell | Re-login SSH or run `sudo docker --config /home/ubuntu/.docker` |
| `sudo` ignored `-E` / `insufficient_scope` | `sudo-rs` ignored `-E` or PAT Read-Only | Use **Read & Write** PAT + `sudo docker --config /home/ubuntu/.docker` |

---

## 12. Security Checklist & Mandatory Cleanup

### Security Hardening
- Never commit `terraform.tfvars`, `*.tfstate`, `.terraform/`, `.env`, `*.pem`, or `kubeconfig`.
- Rotate any PATs, passwords, or certificates exposed during setup/debugging.
- Restrict ports `22`, `8080`, `30090`, and `30030` to `YOUR_IP/32`.
- Use proper CA verification in `kubeconfig` (remove `insecure-skip-tls-verify=true`).

### Stop All AWS Billing
```bash
# 1. Destroy Terraform-managed K3s EC2, VPC, Subnet, IGW, SG, IAM
cd ~/projects/ai-cloudops-platform/terraform
terraform destroy -auto-approve
```
2. **AWS Console → EC2 (`ap-northeast-1`)**: terminate manually created **`jenkins-server`** and verify EBS volumes are deleted.
3. Revoke temporary Docker Hub & GitHub PATs if no longer needed.
