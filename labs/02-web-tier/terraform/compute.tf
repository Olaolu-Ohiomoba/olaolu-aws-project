# Web servers: a launch template (how each server is built) and an Auto
# Scaling group (how many run, where, and what happens when one fails).

# Provider default_tags don't reach the instances and volumes a launch
# template creates, so the same tags are passed explicitly below.
data "aws_default_tags" "current" {}

resource "aws_launch_template" "web" {
  name                   = "olaolu-dev-web"
  description            = "Lab 2 web server: golden image, no SSH, IMDSv2"
  image_id               = data.aws_ami.web.id
  instance_type          = var.instance_type
  update_default_version = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.web.arn
  }

  # Private subnet, no public IP, app security group only. No key pair:
  # admin access is Session Manager (AC-17).
  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.app.id]
    delete_on_termination       = true
  }

  # IMDSv2 required; hop limit 1 so nothing beyond the instance can reach it.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 8
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(data.aws_default_tags.current.tags, { Name = "olaolu-dev-web" })
  }
  tag_specifications {
    resource_type = "volume"
    tags          = merge(data.aws_default_tags.current.tags, { Name = "olaolu-dev-web" })
  }
}

resource "aws_autoscaling_group" "web" {
  name                = "olaolu-dev-web"
  min_size            = var.min_size
  desired_capacity    = var.desired_capacity
  max_size            = var.max_size
  vpc_zone_identifier = sort(data.aws_subnets.private.ids) # 2a + 2b
  target_group_arns   = [aws_lb_target_group.web.arn]

  # Replace a server when the LOAD BALANCER says it's unhealthy (/health),
  # not only when EC2 says the virtual machine is broken (self-healing).
  health_check_type         = "ELB"
  health_check_grace_period = 60

  launch_template {
    id      = aws_launch_template.web.id
    version = aws_launch_template.web.latest_version
  }

  tag {
    key                 = "Name"
    value               = "olaolu-dev-web"
    propagate_at_launch = false # instances get their tags from the launch template
  }
  dynamic "tag" {
    for_each = data.aws_default_tags.current.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false
    }
  }
}
