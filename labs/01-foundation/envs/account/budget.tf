data "aws_caller_identity" "current" {}

# This budget was created in the console (Phase 1) and imported into Terraform in Phase 4.

resource "aws_budgets_budget" "monthly" {
  name             = "olu's-aws-project-monthly"
  budget_type      = "COST"
  limit_amount     = "10.0"
  limit_unit       = "USD"
  time_unit        = "MONTHLY"
  billing_view_arn = "arn:aws:billing::${data.aws_caller_identity.current.account_id}:billingview/primary"
  metrics          = ["UnblendedCost"]

  # Count real usage: exclude credits and refunds, so alerts fire even while credits pay.
  filter_expression {
    not {
      dimensions {
        key    = "RECORD_TYPE"
        values = ["Credit", "Refund"]
      }
    }
  }

  # Lab 6 Phase 4: earlier warnings (50% and 80% replace the old 85%).
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }

  # Weak on this account until about 5 weeks of usage data exist (AWS needs them for forecasts).
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_alert_email]
  }
}

# Lab 6 Phase 4: tripwire for a forgotten resource. A day's real usage over $1 means
# something was left running (a forgotten Lab 2 costs about $2.50 a day; a normal
# 3-hour session about $0.35). Budgets update up to 3 times a day, 8-12 hours apart,
# so expect the email within about 8-24 hours, again each day it keeps running.
resource "aws_budgets_budget" "daily_tripwire" {
  name             = "olaolu-aws-project-daily-tripwire"
  budget_type      = "COST"
  limit_amount     = "1.0"
  limit_unit       = "USD"
  time_unit        = "DAILY"
  billing_view_arn = "arn:aws:billing::${data.aws_caller_identity.current.account_id}:billingview/primary"
  metrics          = ["UnblendedCost"]

  filter_expression {
    not {
      dimensions {
        key    = "RECORD_TYPE"
        values = ["Credit", "Refund"]
      }
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_alert_email]
  }
}
