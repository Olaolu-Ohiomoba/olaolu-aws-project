# Three security groups chained by reference (SC-7):
#   internet --80--> alb --8080--> app --443--> endpoints
# Each rule is its own resource, so every rule shows in plans and drift checks.
# aws_security_group removes AWS's default allow-all egress rule on create.

resource "aws_security_group" "alb" {
  name        = "olaolu-dev-web-alb"
  description = "Lab 2 load balancer: HTTP from the internet, out to the app only"
  vpc_id      = data.aws_vpc.dev.id
  tags        = { Name = "olaolu-dev-web-alb" }
}

resource "aws_security_group" "app" {
  name        = "olaolu-dev-web-app"
  description = "Lab 2 web servers: app port from the load balancer only"
  vpc_id      = data.aws_vpc.dev.id
  tags        = { Name = "olaolu-dev-web-app" }
}

resource "aws_security_group" "endpoints" {
  name        = "olaolu-dev-web-endpoints"
  description = "Lab 2 Session Manager endpoints: HTTPS from the web servers only"
  vpc_id      = data.aws_vpc.dev.id
  tags        = { Name = "olaolu-dev-web-endpoints" }
}

# --- load balancer
resource "aws_vpc_security_group_ingress_rule" "alb_http_in" {
  # checkov:skip=CKV_AWS_260: a public website must accept traffic from everyone; only the load balancer is exposed, servers accept only its security group; production uses 443
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet (no TLS: no domain in this lab)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward requests and health checks to the web servers"
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
  referenced_security_group_id = aws_security_group.app.id
}

# --- web servers
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "App port from the load balancer only"
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "app_to_endpoints" {
  security_group_id            = aws_security_group.app.id
  description                  = "HTTPS to the Session Manager endpoints"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.endpoints.id
}

resource "aws_vpc_security_group_egress_rule" "app_to_s3" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to S3 through the gateway endpoint (SSM Agent updates)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

# --- endpoints (security groups are stateful: replies need no egress rule)
resource "aws_vpc_security_group_ingress_rule" "endpoints_from_app" {
  security_group_id            = aws_security_group.endpoints.id
  description                  = "HTTPS from the web servers only"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.app.id
}
