# Confirm the pinned Availability Zones exist and are available in this Region.
# Filtering on zone-name allowlists the exact zones (Checkov CKV_AWS_394), so the
# result can't silently grow or reorder when AWS adds a zone.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "zone-name"
    values = var.availability_zones
  }

  lifecycle {
    postcondition {
      condition     = length(self.names) == length(var.availability_zones)
      error_message = "One or more pinned Availability Zones are not available in this Region."
    }
  }
}

locals {
  azs = var.availability_zones
}

resource "aws_vpc" "this" {
  # Accepted risk (Checkov), owner Olu, recorded in the Lab 1 README (6E):
  #checkov:skip=CKV2_AWS_11: VPC flow logs deferred to Lab 4 (CloudWatch ingestion cost; no workloads in these VPCs yet). Review in Lab 4.
  cidr_block           = var.cidr_block
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.name}-vpc" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-igw" }
}

# Public subnets: x.x.0.0/24, x.x.1.0/24 ...
resource "aws_subnet" "public" {
  count                   = length(local.azs)
  vpc_id                  = aws_vpc.this.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(var.cidr_block, 8, count.index)
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.name}-public-${local.azs[count.index]}"
    Tier = "public"
  }
}

# Private subnets: x.x.10.0/24, x.x.11.0/24 ...
resource "aws_subnet" "private" {
  count             = length(local.azs)
  vpc_id            = aws_vpc.this.id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(var.cidr_block, 8, count.index + 10)

  tags = {
    Name = "${var.name}-private-${local.azs[count.index]}"
    Tier = "private"
  }
}

# Public route table: default route to the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "${var.name}-public-rt" }
}

resource "aws_route_table_association" "public" {
  count          = length(local.azs)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private route table: no route to the internet (no NAT gateway, by design).
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-private-rt" }
}

resource "aws_route_table_association" "private" {
  count          = length(local.azs)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# Take control of the VPC's default security group and remove all its rules.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  # "No rules" must be declared, not just left unset: ingress/egress are optional + computed,
  # so when they are omitted Terraform adopts whatever rules exist and never reports drift.
  # Empty lists make "no rules" the desired state: a rule added in the console shows as drift
  # and the next apply revokes it (found in Lab 1 Phase 7C).
  ingress = []
  egress  = []

  tags = { Name = "${var.name}-default-sg-locked" }
}