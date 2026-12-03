# Lab 1 Phase 7D-2: deliberate AccessDenied drill (temporary; removed by a revert PR).
# A DHCP options set costs nothing and is NOT associated with the VPC, so it changes no traffic.
# The apply role (olaolu-gha-apply) has no ec2:CreateDhcpOptions permission on purpose:
# the plan passes (read-only role can describe), but apply in dev must fail with UnauthorizedOperation,
# and prod must never start. This proves least privilege holds inside a real pipeline run.
resource "aws_vpc_dhcp_options" "drill" {
  domain_name_servers = ["AmazonProvidedDNS"]

  tags = { Name = "olaolu-dev-7d2-accessdenied-drill" }
}
