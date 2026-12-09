mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { name = "us-west-2" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-latest" }
  }
  mock_data "aws_ec2_instance_type" {
    defaults = { default_vcpus = 4, memory_size = 8192 }
  }
  mock_resource "aws_autoscaling_group" {
    defaults = { arn = "arn:aws:autoscaling:us-west-2:111122223333:autoScalingGroup:x" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/r" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::111122223333:instance-profile/p" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1, arn = "arn:aws:ec2:us-west-2:111122223333:launch-template/lt" }
  }
}

variables {
  fleeting_plugin_aws_version = "1.0.0"
  gitlab_runner_version       = "18.5.0"
  aws_vpc_id                  = "vpc-1"
  aws_subnet_ids              = ["subnet-a", "subnet-b"]
  architectures               = ["amd64"]
  environment                 = "test"
  runner_ssm_token_amd64 = {
    name   = "gitlab-runner-amd64-token"
    arn    = "arn:aws:ssm:us-west-2:111122223333:parameter/gitlab-runner-amd64-token"
    region = "us-west-2"
  }
  runner_instance_amd64 = {
    name_prefix = "gitlab-runner-amd64"
    ami_id      = "ami-amd64"
    type        = "c7i.xlarge"
  }
}

run "blue_green_by_default" {
  command = apply

  assert {
    condition = (
      aws_autoscaling_group.runner_manager.name == "gitlab-runner-manager-test" &&
      output.runner_manager_asg_name == "gitlab-runner-manager-test" &&
      aws_autoscaling_group.runner_manager.min_size == 1 &&
      aws_autoscaling_group.runner_manager.desired_capacity == 1 &&
      aws_autoscaling_group.runner_manager.max_size == 2 &&
      aws_autoscaling_group.runner_manager.vpc_zone_identifier == toset(["subnet-a", "subnet-b"])
    )
    error_message = "The Manager is an Auto Scaling group of one, in every subnet, with room for a second Manager during a handover."
  }

  assert {
    condition = (
      one(one(aws_autoscaling_group.runner_manager.instance_refresh).preferences).min_healthy_percentage == 100 &&
      one(one(aws_autoscaling_group.runner_manager.instance_refresh).preferences).max_healthy_percentage == 200 &&
      one(aws_autoscaling_group.runner_manager.instance_maintenance_policy).min_healthy_percentage == 100 &&
      one(aws_autoscaling_group.runner_manager.instance_maintenance_policy).max_healthy_percentage == 200
    )
    error_message = "A blue_green refresh, and a health replacement, start the new Manager before the old one goes."
  }

  assert {
    condition = (
      one(aws_autoscaling_group.runner_manager.initial_lifecycle_hook).name == "runner-started" &&
      one(aws_autoscaling_group.runner_manager.initial_lifecycle_hook).lifecycle_transition == "autoscaling:EC2_INSTANCE_LAUNCHING" &&
      one(aws_autoscaling_group.runner_manager.initial_lifecycle_hook).default_result == "ABANDON" &&
      one(aws_autoscaling_group.runner_manager.initial_lifecycle_hook).heartbeat_timeout == 900
    )
    error_message = "A new Manager is in service only once its runner has started, and is abandoned after launch_timeout."
  }

  assert {
    condition = (
      length(aws_autoscaling_lifecycle_hook.runner_manager_drained) == 1 &&
      aws_autoscaling_lifecycle_hook.runner_manager_drained[0].lifecycle_transition == "autoscaling:EC2_INSTANCE_TERMINATING" &&
      aws_autoscaling_lifecycle_hook.runner_manager_drained[0].default_result == "CONTINUE"
    )
    error_message = "A terminating Manager is held while it drains."
  }

  assert {
    condition = (
      keys(aws_autoscaling_group.gitlab_runner_instance) == ["amd64", "amd64/green"] &&
      aws_autoscaling_group.gitlab_runner_instance["amd64"].name == "gitlab-runner-amd64-asg" &&
      aws_autoscaling_group.gitlab_runner_instance["amd64/green"].name == "gitlab-runner-amd64-asg-green" &&
      output.pools.amd64.green_asg_name == "gitlab-runner-amd64-asg-green"
    )
    error_message = "Every instance group exists twice; blue keeps its name and its place in state."
  }

  assert {
    condition = alltrue([for s in [
      "base64 -d | gunzip > /usr/local/bin/gitlab-runner-claim-color",
      "/usr/local/bin/gitlab-runner-claim-color \"gitlab-runner-manager-test\" \"runner-started\" 7800)",
      "apply_color /etc/gitlab-runner/config.toml",
      "name = \"gitlab-runner-amd64-asg__RUNNER_COLOR_SUFFIX__\"",
      "delete_instances_on_shutdown = true",
      "KillSignal=SIGQUIT\nKillMode=mixed\nTimeoutStopSec=7200\n",
      "ExecStart=/usr/local/bin/gitlab-runner-drain gitlab-runner-manager-test runner-drained\n",
      "systemctl enable --now gitlab-runner-drain",
      "--lifecycle-hook-name \"runner-started\" --instance-id \"$instance_id\" --lifecycle-action-result CONTINUE",
    ] : strcontains(base64decode(aws_launch_template.runner_manager.user_data), s)])
    error_message = "The Manager claims a color, names that color's groups, drains on termination and goes in service once its runner runs."
  }

  assert {
    condition = (
      jsondecode(aws_iam_role_policy.runner_manager_lifecycle.policy).Statement[0].Resource == "arn:aws:autoscaling:us-west-2:111122223333:autoScalingGroup:*:autoScalingGroupName/gitlab-runner-manager-test" &&
      jsondecode(aws_iam_role_policy.runner_manager_lifecycle.policy).Statement[1].Action == "ec2:CreateTags" &&
      jsondecode(aws_iam_role_policy.runner_manager_lifecycle.policy).Statement[1].Condition.StringEquals["ec2:ResourceTag/aws:autoscaling:groupName"] == "gitlab-runner-manager-test" &&
      jsondecode(aws_iam_role_policy.runner_manager_lifecycle.policy).Statement[1].Condition["ForAllValues:StringEquals"]["aws:TagKeys"] == ["gitlab-runner-color"]
    )
    error_message = "The Manager may answer its own group's lifecycle hooks, and tag only its group's instances, only with its color."
  }

  assert {
    condition     = contains(jsondecode(aws_iam_role_policy.gitlab_runner_manager.policy).Statement[2].Condition.StringEquals["ec2:ResourceTag/aws:autoscaling:groupName"], "gitlab-runner-amd64-asg-green")
    error_message = "The Manager may reach the green groups' instances too."
  }
}

run "replace" {
  command = apply

  variables {
    runner_manager = { replacement = "replace" }
  }

  assert {
    condition = (
      aws_autoscaling_group.runner_manager.max_size == 1 &&
      one(one(aws_autoscaling_group.runner_manager.instance_refresh).preferences).min_healthy_percentage == 0 &&
      one(one(aws_autoscaling_group.runner_manager.instance_refresh).preferences).max_healthy_percentage == 100 &&
      length(aws_autoscaling_lifecycle_hook.runner_manager_drained) == 0
    )
    error_message = "replace terminates the old Manager first and holds it for nothing."
  }

  assert {
    condition     = keys(aws_autoscaling_group.gitlab_runner_instance) == ["amd64"] && output.pools.amd64.green_asg_name == null
    error_message = "replace has one color."
  }

  assert {
    condition = (
      !strcontains(base64decode(aws_launch_template.runner_manager.user_data), "claim-color") &&
      !strcontains(base64decode(aws_launch_template.runner_manager.user_data), "gitlab-runner-drain") &&
      !strcontains(base64decode(aws_launch_template.runner_manager.user_data), "__RUNNER_COLOR") &&
      !strcontains(base64decode(aws_launch_template.runner_manager.user_data), "delete_instances_on_shutdown") &&
      strcontains(base64decode(aws_launch_template.runner_manager.user_data), "name = \"gitlab-runner-amd64-asg\"") &&
      strcontains(base64decode(aws_launch_template.runner_manager.user_data), "KillSignal=SIGQUIT") &&
      strcontains(base64decode(aws_launch_template.runner_manager.user_data), "--lifecycle-hook-name \"runner-started\"")
    )
    error_message = "replace names the groups as they are and still stops the runner gracefully and completes the launch hook."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.runner_manager_lifecycle.policy).Statement) == 1
    error_message = "replace has no color to tag."
  }
}

run "timeouts_reach_the_manager" {
  command = plan

  variables {
    runner_manager = { drain_timeout = 3600, launch_timeout = 600 }
  }

  assert {
    condition = (
      strcontains(base64decode(aws_launch_template.runner_manager.user_data), "TimeoutStopSec=3600\n") &&
      strcontains(base64decode(aws_launch_template.runner_manager.user_data), "\"runner-started\" 4200)") &&
      one(aws_autoscaling_group.runner_manager.initial_lifecycle_hook).heartbeat_timeout == 600
    )
    error_message = "drain_timeout is systemd's stop timeout, plus ten minutes how long a new Manager waits for a color; launch_timeout is the launch hook's."
  }
}

run "the_drain_stops_the_fleetci_watchdogs_first" {
  command = plan

  variables {
    runner_fleetci_amd64 = {}
  }

  assert {
    condition     = strcontains(base64decode(aws_launch_template.runner_manager.user_data), "ExecStart=/usr/local/bin/gitlab-runner-drain gitlab-runner-manager-test runner-drained fleetci-watchdog@amd64\n")
    error_message = "A fleetci watchdog would start the draining runner again."
  }

  assert {
    condition     = strcontains(base64decode(aws_launch_template.runner_manager.user_data), "apply_color /etc/fleetci/amd64.toml")
    error_message = "fleetci's config names the claimed color's groups."
  }
}

run "an_unknown_replacement_is_refused" {
  command = plan

  variables {
    runner_manager = { replacement = "rolling" }
  }

  expect_failures = [var.runner_manager]
}

run "a_drain_longer_than_the_hook_can_hold_is_refused" {
  command = plan

  variables {
    runner_manager = { drain_timeout = 36000 }
  }

  expect_failures = [var.runner_manager]
}
