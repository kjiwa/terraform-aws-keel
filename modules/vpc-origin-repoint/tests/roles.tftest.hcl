mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_instances" {
    defaults = { ids = ["i-0abc"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "archive" {}

variables {
  name             = "demo"
  region           = "us-east-1"
  asg_name         = "demo-asg"
  distribution_id  = "EDIST"
  distribution_arn = "arn:aws:cloudfront::123456789012:distribution/EDIST"
  roles = {
    web = { origin_id = "demo", http_port = 9000, primary = true }
  }
}

run "no_roles_is_rejected" {
  command = plan

  variables {
    roles = {}
  }

  expect_failures = [var.roles]
}

run "no_primary_is_rejected" {
  command = plan

  variables {
    roles = {
      web = { origin_id = "demo", http_port = 9000 }
    }
  }

  expect_failures = [var.roles]
}

run "two_primaries_are_rejected" {
  command = plan

  variables {
    roles = {
      web = { origin_id = "demo", http_port = 9000, primary = true }
      api = { origin_id = "demo-api", http_port = 9001, primary = true }
    }
  }

  expect_failures = [var.roles]
}

run "role_keys_must_be_lowercase_words" {
  command = plan

  variables {
    roles = {
      Web = { origin_id = "demo", http_port = 9000, primary = true }
    }
  }

  expect_failures = [var.roles]
}

run "name_must_be_a_lowercase_word" {
  command = plan

  variables {
    name = "Demo_App"
  }

  expect_failures = [var.name]
}

run "roles_sharing_suffixes_are_rejected" {
  command = plan

  variables {
    roles = {
      web = { origin_id = "demo", http_port = 9000, primary = true }
      api = { origin_id = "demo-api", http_port = 9001 }
    }
  }

  expect_failures = [var.roles]
}
