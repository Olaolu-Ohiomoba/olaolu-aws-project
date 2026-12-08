# Application Load Balancer in the public subnets. It sends traffic only to
# servers whose /health check passes.

resource "aws_lb" "web" {
  # checkov:skip=CKV_AWS_150: lab load balancer is destroyed after every session; production enables deletion protection
  # checkov:skip=CKV_AWS_91: 1-2 hour sessions; a log bucket destroyed with them adds little (CloudTrail records API calls); request logging is Lab 4; production sends access logs to S3
  # checkov:skip=CKV2_AWS_20: no domain, so no TLS certificate and no HTTPS to redirect to (documented limitation); production redirects HTTP to HTTPS
  # checkov:skip=CKV2_AWS_28: no WAF in a lab with no real users (web ACL charge); production uses AWS WAF managed rules
  name               = "olaolu-dev-web"
  load_balancer_type = "application"
  internal           = false
  subnets            = sort(data.aws_subnets.public.ids) # 2a + 2b
  security_groups    = [aws_security_group.alb.id]

  drop_invalid_header_fields = true  # reject malformed HTTP headers (request smuggling)
  enable_deletion_protection = false # lab: destroyed after every session
}

resource "aws_lb_target_group" "web" {
  # checkov:skip=CKV_AWS_378: load balancer to server traffic stays inside the VPC on private subnets; TLS would end at the load balancer in production
  name                 = "olaolu-dev-web"
  port                 = var.app_port
  protocol             = "HTTP"
  vpc_id               = data.aws_vpc.dev.id
  deregistration_delay = 30 # seconds to finish requests before a server is removed

  # Decision 4A-2: every 15 s; 2 failures in a row = out of service (~30 s).
  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

# Plain HTTP: a TLS certificate needs a domain this lab doesn't buy
# (documented limitation).
resource "aws_lb_listener" "http" {
  # checkov:skip=CKV_AWS_2: no domain, so no TLS certificate (documented limitation); production uses an HTTPS listener with an ACM certificate
  # checkov:skip=CKV_AWS_103: TLS policy applies only to HTTPS listeners; none without a certificate; production uses TLS 1.2 or later
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web.arn
  }
}
