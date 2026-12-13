output "instance_id" {
  value = aws_instance.web.id
}

output "public_ip" {
  value = aws_eip.web.public_ip
}

output "url" {
  value = "http://${local.fqdn}"
}

output "admin_shell" {
  description = "Shell access without SSH keys or open port 22"
  value       = "aws ssm start-session --target ${aws_instance.web.id} --region ${var.region}"
}