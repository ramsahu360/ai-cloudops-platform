output "vpc_id" {
  value = module.networking.vpc_id
}

output "public_subnet_id" {
  value = module.networking.public_subnet_id
}

output "k3s_public_ip" {
  value = module.ec2.public_ip
}

output "frontend_url" {
  value = "http://${module.ec2.public_ip}:30080"
}

output "prometheus_url" {
  value = "http://${module.ec2.public_ip}:30090"
}

output "grafana_url" {
  value = "http://${module.ec2.public_ip}:30030"
}

output "iam_role_arn" {
  value = module.iam.role_arn
}
