variables {
  configuration_set_name = "example-transactional"
  domain                 = "example.com"
}

provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

run "a_topic_created_in_the_same_plan_works_with_notifications_enabled_true" {
  command = plan

  module {
    source = "./tests/fixtures/unknown_topic"
  }

  variables {
    notifications_enabled = true
  }

  assert {
    condition     = output.configuration_set_name == "example-transactional"
    error_message = "An unknown notification_topic_arn must plan instead of failing with Invalid count argument."
  }
}

run "a_topic_created_in_the_same_plan_works_with_notifications_enabled_false" {
  command = plan

  module {
    source = "./tests/fixtures/unknown_topic"
  }

  variables {
    notifications_enabled = false
  }

  assert {
    condition     = output.configuration_set_name == "example-transactional"
    error_message = "An unknown notification_topic_arn must plan instead of failing with Invalid count argument."
  }
}

run "a_known_topic_creates_the_event_destination_by_default" {
  command = plan

  variables {
    notification_topic_arn = "arn:aws:sns:us-west-2:123456789012:example"
  }

  assert {
    condition     = one(aws_sesv2_configuration_set_event_destination.notifications[*].event_destination[0].sns_destination[0].topic_arn) == "arn:aws:sns:us-west-2:123456789012:example"
    error_message = "A known notification_topic_arn alone must still create the event destination."
  }
}

run "notifications_enabled_true_creates_the_event_destination" {
  command = plan

  variables {
    notification_topic_arn = "arn:aws:sns:us-west-2:123456789012:example"
    notifications_enabled  = true
  }

  assert {
    condition     = length(aws_sesv2_configuration_set_event_destination.notifications) == 1
    error_message = "notifications_enabled = true must create the event destination."
  }
}

run "notifications_enabled_false_creates_no_event_destination" {
  command = plan

  variables {
    notification_topic_arn = "arn:aws:sns:us-west-2:123456789012:example"
    notifications_enabled  = false
  }

  assert {
    condition     = length(aws_sesv2_configuration_set_event_destination.notifications) == 0
    error_message = "notifications_enabled = false must win over a set notification_topic_arn."
  }
}

run "no_topic_creates_no_event_destination" {
  command = plan

  assert {
    condition     = length(aws_sesv2_configuration_set_event_destination.notifications) == 0
    error_message = "A null notification_topic_arn must create no event destination."
  }
}

run "notifications_enabled_without_a_topic_is_rejected" {
  command = plan

  variables {
    notifications_enabled = true
  }

  expect_failures = [aws_sesv2_configuration_set.this]
}
