# Private access to AWS services: the servers have no internet route (D4).

# S3 gateway endpoint: a free route-table entry (SSM Agent updates come from S3).
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = data.aws_vpc.dev.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [data.aws_route_table.private.id]
  tags              = { Name = "olaolu-dev-web-s3" }
}

# Session Manager interface endpoints: one AZ only (ADR-003). If that AZ fails,
# admin access is lost, not the website. $0.01 per hour each.
resource "aws_vpc_endpoint" "ssm" {
  for_each = toset(["ssm", "ssmmessages", "ec2messages"])

  vpc_id              = data.aws_vpc.dev.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [data.aws_subnet.endpoints.id]
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true
  tags                = { Name = "olaolu-dev-web-${each.key}" }
}
