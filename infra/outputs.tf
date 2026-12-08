output "public_ip" {
  value = aws_instance.k3s.public_ip
}

output "ssh_command" {
  value = "ssh -i ~/.ssh/voting-app ubuntu@${aws_instance.k3s.public_ip}"
}

output "vote_url" {
  value = "http://${aws_instance.k3s.public_ip}:31000"
}

output "result_url" {
  value = "http://${aws_instance.k3s.public_ip}:31001"
}

output "github_deploy_role_arn" {
  value = aws_iam_role.github_deploy.arn
}