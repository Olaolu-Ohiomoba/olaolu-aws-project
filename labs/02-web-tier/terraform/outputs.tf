output "vpc_id" {
  description = "Lab 1 dev VPC found by its Name tag."
  value       = data.aws_vpc.dev.id
}

output "public_subnet_ids" {
  description = "Subnets for the load balancer."
  value       = sort(data.aws_subnets.public.ids)
}

output "private_subnet_ids" {
  description = "Subnets for the web servers (no internet route)."
  value       = sort(data.aws_subnets.private.ids)
}

output "ami" {
  description = "Golden image the web servers will launch from."
  value       = "${data.aws_ami.web.id} (${data.aws_ami.web.name})"
}

output "web_url" {
  description = "Open this in a browser once the targets are healthy."
  value       = "http://${aws_lb.web.dns_name}"
}
