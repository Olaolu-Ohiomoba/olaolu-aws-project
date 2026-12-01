module "baseline" {
  source = "../../../../modules/account-baseline"

  trail_name         = "olaolu-aws-project-trail"
  trail_bucket_name  = "olaolu-aws-project-cloudtrail-afbd78"
  log_retention_days = 365
}
