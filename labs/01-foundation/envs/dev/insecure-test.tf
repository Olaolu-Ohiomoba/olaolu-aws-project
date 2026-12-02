# 6E-D DELIBERATE INSECURE CHANGE: DO NOT MERGE.
# Purpose: prove that the Checkov required check blocks a dangerous change
# before it can reach main (and therefore before it can reach AWS).
# Expected: checkov FAILS on CKV_AWS_24 (SSH open to 0.0.0.0/0) and the
# PR's merge button is blocked. The PR is closed without merging.
resource "aws_security_group" "insecure_ssh_test" {
  name        = "olaolu-dev-insecure-ssh-test"
  description = "6E-D deliberate failure test - never merged"
  vpc_id      = module.network.vpc_id

  ingress {
    description = "SSH from anywhere - deliberately insecure"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
