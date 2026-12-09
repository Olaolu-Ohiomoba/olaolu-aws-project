# Phase 5: capacity follows load, and a rollout stops on unhealthy servers.

# Target tracking: AWS adds servers when average CPU across the group stays
# above 50% and removes them when it falls (between min_size and max_size).
# AWS creates and manages the CloudWatch alarms behind this policy.
resource "aws_autoscaling_policy" "cpu_target" {
  name                   = "olaolu-dev-web-cpu50"
  autoscaling_group_name = aws_autoscaling_group.web.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 50
  }
}

# "Stop the rollout" signal for instance refresh: a target the load balancer
# marks unhealthy in 3 one-minute periods in a row. A new server can be
# unhealthy for ~30 s while it boots (seen in Phase 5 session A, p5-03), so a
# 1-minute rule could roll back a good release; a broken image stays unhealthy
# and trips this after ~3-4 minutes (instead of AWS's one-hour retry).
# Missing data (no traffic yet) counts as OK.
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "olaolu-dev-web-unhealthy-targets"
  alarm_description   = "Lab 2: a web server failed the load balancer health check; stops and rolls back an instance refresh"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.web.arn_suffix
    TargetGroup  = aws_lb_target_group.web.arn_suffix
  }
}
