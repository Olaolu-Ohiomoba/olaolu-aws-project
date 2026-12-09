# Lookups only: Lab 2 reuses the Lab 1 dev network (decision D2) and the
# Phase 3 golden image. Everything is found by tags and names, never by ID,
# so the code keeps working after dev is destroyed and rebuilt (Lab 1, 7E).

data "aws_vpc" "dev" {
  tags = {
    Name = "${var.network_name}-vpc"
  }
}

data "aws_subnets" "public" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.dev.id]
  }
  tags = {
    Tier = "public"
  }
}

data "aws_subnets" "private" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.dev.id]
  }
  tags = {
    Tier = "private"
  }
}

# The newest golden image built by Packer in Phase 3 (owned by this account).
data "aws_ami" "web" {
  owners      = ["self"]
  most_recent = true

  filter {
    name   = "name"
    values = [var.image_name_pattern]
  }
  filter {
    name   = "tag:Lab"
    values = ["02-web-tier"]
  }
  filter {
    name   = "state"
    values = ["available"]
  }
}

# The private route table (S3 gateway endpoint route) and the private subnet
# in the endpoint AZ (Session Manager interface endpoints, ADR-003).
data "aws_route_table" "private" {
  vpc_id = data.aws_vpc.dev.id
  tags = {
    Name = "${var.network_name}-private-rt"
  }
}

data "aws_subnet" "endpoints" {
  vpc_id = data.aws_vpc.dev.id
  tags = {
    Name = "${var.network_name}-private-${var.endpoint_az}"
  }
}
