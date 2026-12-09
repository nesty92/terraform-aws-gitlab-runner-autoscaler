# The Runner Manager: an Auto Scaling group of one, so that a change to its
# AMI or user data is an instance refresh, and runner_manager.replacement says
# how the new Manager takes over.
#
# blue_green: every instance group exists twice, blue and green. A new Manager
# claims the color no running Manager holds, so it never shares its instances
# with the old one: GitLab Runner removes, at startup, every instance it has no
# state for, and those would be the old Manager's running jobs. The refresh
# starts the new Manager first, and the old one drains while the terminate
# lifecycle hook holds it.
#
# replace: one color, and the refresh terminates the old Manager first.

locals {
  blue_green = var.runner_manager.replacement == "blue_green"

  manager_name           = format("gitlab-runner-manager-%s", var.environment)
  manager_launch_hook    = "runner-started"
  manager_terminate_hook = "runner-drained"

  # What a Manager writes into its configuration once it has claimed a color:
  # the suffix of its instance groups' names ("" for blue, "-green") and the
  # color itself.
  color_suffix = local.blue_green ? "__RUNNER_COLOR_SUFFIX__" : ""
  color_label  = "__RUNNER_COLOR__"

  # Every [[runners]] entry's [runners.autoscaler] with blue_green: a draining
  # Manager deletes its instances after its last job, so the color it leaves
  # is empty for the next Manager.
  color_autoscaler = local.blue_green ? { delete_instances_on_shutdown = true } : {}

  # Every instance group, keyed as in state: blue keeps the pool's own key,
  # green is <key>/green.
  worker_groups = merge(
    { for key in local.pool_order : key => { pool = key, name = format("gitlab-runner-%s-asg", key) } },
    !local.blue_green ? {} : {
      for key in local.pool_order : format("%s/green", key) => { pool = key, name = format("gitlab-runner-%s-asg-green", key) }
    },
  )

  manager_asg_arn = format(
    "arn:aws:autoscaling:%s:%s:autoScalingGroup:*:autoScalingGroupName/%s",
    data.aws_region.current.name, data.aws_caller_identity.current.account_id, local.manager_name,
  )
}

resource "aws_launch_template" "runner_manager" {
  name                   = local.manager_name
  image_id               = coalesce(var.runner_manager.ami_id, try(data.aws_ami.amazon_linux_2[0].id, null))
  instance_type          = var.runner_manager_instance_type
  update_default_version = true
  ebs_optimized          = true

  iam_instance_profile {
    name = aws_iam_instance_profile.runner_manager.name
  }

  monitoring {
    enabled = true
  }

  network_interfaces {
    security_groups             = [aws_security_group.runner_manager.id]
    associate_public_ip_address = false
    delete_on_termination       = true
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      encrypted             = true
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  user_data = base64encode(templatefile("${path.module}/templates/runner_manager_user_data.tftpl", {
    aws_region         = data.aws_region.current.name,
    runners_config     = local.template_runner_config
    runners_gitlab_url = var.gitlab_instance_url
    runner_tokens      = { for arch in var.architectures : arch => local.runner_tokens[arch] if local.runner_tokens[arch] != null }
    runner_pools = [
      for key in local.pool_keys : {
        key              = key
        token            = var.runner_pools[key].token
        placeholder      = local.pool_token_placeholders[key]
        on_invalid_token = var.runner_pools[key].on_invalid_token
        config           = local.pool_runner_configs[key]
      }
    ]

    fleetci                     = local.fleetci_manager
    prometheus_agent            = local.prometheus_agent
    fleeting_plugin_aws_version = var.fleeting_plugin_aws_version
    gitlab_runner_version       = var.gitlab_runner_version
    enable_ssm_agent            = var.runner_manager.enable_ssm_agent
    ecr_credential_helper       = var.ecr_job_images != null

    manager_asg    = local.manager_name
    launch_hook    = local.manager_launch_hook
    terminate_hook = local.manager_terminate_hook
    drain_timeout  = var.runner_manager.drain_timeout
    blue_green     = local.blue_green
    # Compressed: EC2 takes at most 16 KB of user data.
    claim_script = local.blue_green ? base64gzip(file("${path.module}/templates/manager_claim_color.sh")) : ""
    drain_script = local.blue_green ? base64gzip(file("${path.module}/templates/manager_drain.sh")) : ""
    # Stopped before a drain, so that none starts gitlab-runner again.
    drain_stops_first = join(" ", [for runner in try(local.fleetci_manager.runners, []) : format("fleetci-watchdog@%s", runner.key) if runner.watchdog])
    # A Manager waits this long for a free color: the old one's drain, and
    # some room.
    claim_give_up = var.runner_manager.drain_timeout + 600
  }))

  tag_specifications {
    resource_type = "volume"
    tags          = local.tags
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(local.fleetci_refused.executor) == 0
      error_message = "fleetci needs the docker-autoscaler executor, which gives each job its VM through vm_isolation: ${join(", ", local.fleetci_refused.executor)}."
    }

    precondition {
      condition     = length(local.fleetci_refused.names) == 0
      error_message = "fleetci class names must match ^[a-z0-9][a-z0-9-]{0,29}$, such as 2vcpu-4gb, and a runner's own class can't also be one of its classes: ${join(", ", local.fleetci_refused.names)}."
    }

    precondition {
      condition     = length(local.fleetci_refused.classes) == 0
      error_message = "Each fleetci class needs architecture amd64 or arm64, at least one instance type, and max_instances, capacity_per_instance and max_use_count of at least 1: ${join(", ", local.fleetci_refused.classes)}."
    }

    precondition {
      condition     = length(local.fleetci_refused.spot) == 0
      error_message = "A fleetci class's spot_allocation_strategy must be ${join(", ", local.fleetci_spot_strategies)}: ${join(", ", local.fleetci_refused.spot)}."
    }

    precondition {
      condition     = length(local.fleetci_refused.reuse_with_github) == 0
      error_message = "fleetci with github needs one job per VM on every class: GitHub steps run on the VM itself, so a job could read or change another job's VM. Set capacity_per_instance = 1 and max_use_count = 1 on the runner's autoscaler options (docker-autoscaler's default max_use_count is 10) and on its classes. To reuse VMs for GitLab and serve GitHub too, use two runners, one reusing and one single-use with github: ${join(", ", local.fleetci_refused.reuse_with_github)}."
    }

    precondition {
      condition     = length(local.fleetci_repos) == length(distinct(local.fleetci_repos))
      error_message = "A GitHub repo can be served by one fleetci runner only: two would each start a runner for the same queued job."
    }
  }
}

resource "aws_autoscaling_group" "runner_manager" {
  name                = local.manager_name
  vpc_zone_identifier = var.aws_subnet_ids
  min_size            = 1
  # Room for the new Manager next to the draining one.
  max_size          = local.blue_green ? 2 : 1
  desired_capacity  = 1
  health_check_type = "EC2"
  # The first Manager is in service once its runner has started.
  wait_for_capacity_timeout = format("%ds", var.runner_manager.launch_timeout + 300)

  launch_template {
    id      = aws_launch_template.runner_manager.id
    version = aws_launch_template.runner_manager.latest_version
  }

  # A Manager is in service once its user data has started gitlab-runner and
  # completed this hook. One that has not by launch_timeout is abandoned, and
  # a refresh that started it stops with the old Manager still in service.
  initial_lifecycle_hook {
    name                 = local.manager_launch_hook
    lifecycle_transition = "autoscaling:EC2_INSTANCE_LAUNCHING"
    default_result       = "ABANDON"
    heartbeat_timeout    = var.runner_manager.launch_timeout
  }

  # blue_green replaces an unhealthy Manager the same way as a refresh does:
  # the new one first.
  instance_maintenance_policy {
    min_healthy_percentage = local.blue_green ? 100 : 0
    max_healthy_percentage = local.blue_green ? 200 : 100
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = local.blue_green ? 100 : 0
      max_healthy_percentage = local.blue_green ? 200 : 100
    }
    triggers = ["tag"]
  }

  dynamic "tag" {
    for_each = merge(local.tags, { Name = local.manager_name })

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  # The user data reads the tokens, claims a color and completes the launch
  # hook with these: a Manager that boots before them is abandoned.
  depends_on = [
    aws_iam_role_policy.gitlab_runner_manager,
    aws_iam_role_policy.runner_manager_lifecycle,
    aws_iam_role_policy.ssm_read_runner_tokens,
    aws_iam_role_policy_attachment.runner_manager_ssm_managed_instance_core,
  ]
}

# Holds a terminating Manager while it drains. The drain service on the
# Manager records a heartbeat every minute until gitlab-runner has exited,
# which systemd ensures within drain_timeout, then completes the hook.
resource "aws_autoscaling_lifecycle_hook" "runner_manager_drained" {
  count = local.blue_green ? 1 : 0

  name                   = local.manager_terminate_hook
  autoscaling_group_name = aws_autoscaling_group.runner_manager.name
  lifecycle_transition   = "autoscaling:EC2_INSTANCE_TERMINATING"
  default_result         = "CONTINUE"
  heartbeat_timeout      = 300
}

resource "aws_iam_role_policy" "runner_manager_lifecycle" {
  name = format("gitlab-runner-manager-lifecycle-%s", var.environment)
  role = aws_iam_role.runner_manager.id

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = concat(
      [
        {
          Sid    = "TellTheGroupWhereThisManagerIs"
          Effect = "Allow"
          Action = [
            "autoscaling:CompleteLifecycleAction",
            "autoscaling:RecordLifecycleActionHeartbeat",
          ]
          Resource = local.manager_asg_arn
        },
      ],
      !local.blue_green ? [] : [
        {
          Sid      = "ClaimAColor"
          Effect   = "Allow"
          Action   = "ec2:CreateTags"
          Resource = format("arn:aws:ec2:%s:%s:instance/*", data.aws_region.current.name, data.aws_caller_identity.current.account_id)
          Condition = {
            StringEquals = {
              "ec2:ResourceTag/aws:autoscaling:groupName" = local.manager_name
            }
            "ForAllValues:StringEquals" = {
              "aws:TagKeys" = ["gitlab-runner-color"]
            }
          }
        },
      ],
    )
  })
}
