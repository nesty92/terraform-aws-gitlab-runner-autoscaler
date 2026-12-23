# Terraform Module: GitLab Runner Autoscaler on AWS Spot Instances

[![Validation](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/actions/workflows/validation.yml/badge.svg?branch=main)](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/actions/workflows/validation.yml)
[![Security](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/actions/workflows/security.yml/badge.svg?branch=main)](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/actions/workflows/security.yml)
[![Terraform](https://img.shields.io/badge/terraform-%3E%3D1.9-623CE4?logo=terraform)](https://www.terraform.io)
[![OpenTofu](https://img.shields.io/badge/opentofu-compatible-FFDA18?logo=opentofu&logoColor=black)](https://opentofu.org)
[![Release](https://img.shields.io/github/v/release/nesty92/terraform-aws-gitlab-runner-autoscaler?sort=semver)](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/releases)
[![License](https://img.shields.io/github/license/nesty92/terraform-aws-gitlab-runner-autoscaler)](LICENSE)

This Terraform module provides a reusable infrastructure configuration for deploying GitLab Runner instances on AWS Spot Instances. Using the AWS Fleeting plugin, the Runner instances can be automatically scaled based on the number of jobs in the GitLab CI/CD pipeline. The module supports both ARM64 and AMD64 architectures.

## Architecture

This module use a single GitLab Runner Manager instance to manage multiple GitLab Runner instances. The Runner Manager is responsible for scheduling jobs on the Runner instances and scaling the number of instances based on the number of jobs in the GitLab CI/CD pipeline.

The Runner Manager runs in an Auto Scaling group of one (see [Replacing the Runner Manager](#replacing-the-runner-manager)) and the Runner instances are deployed as AWS Spot Instances. The Runner instances are managed by an Auto Scaling Group and are launched using a Launch Template.

[![Architecture Diagram](https://raw.githubusercontent.com/nesty92/terraform-aws-gitlab-runner-autoscaler/main/docs/architecture.png)](https://raw.githubusercontent.com/nesty92/terraform-aws-gitlab-runner-autoscaler/main/docs/architecture.png)
*Architecture Diagram - See: [GitLab Runner Autoscaler documentation](https://docs.gitlab.com/runner/runner_autoscale/#gitlab-runner-autoscaler) for more details*

With fleetci turned on for a runner, that runner drives its VMs through fleetci instead of fleeting-plugin-aws, and each job gets a fresh VM from the class it names:

```mermaid
flowchart LR
  gl[GitLab] -- "job with FLEETCI_CLASS" --> gr
  gh[GitHub Actions] -- "queued job, runs-on: fleetci-&lt;class&gt;" --> fc
  subgraph manager [Runner Manager]
    gr[gitlab-runner<br>runner-amd64, docker-autoscaler] -- "vm_isolation: class-&lt;class&gt;" --> fc[fleeting-plugin-fleetci-amd64]
  end
  fc -- "one fleeting-plugin-aws per class" --> a1[ASG amd64: 2vcpu-4gb]
  fc --> a2[ASG amd64-1vcpu-2gb]
  fc --> a3[ASG amd64-8vcpu-16gb]
  a1 -. "one VM per job, removed after" .-> vm[(VM: Docker,<br>actions/runner)]
```

GitLab jobs run in a container on their VM. GitHub jobs run on the VM itself through a just-in-time runner that fleetci registers and starts over SSH. See [Per-Job VM Classes](#per-job-vm-classes-fleetci).

## Multiple Instance Types

By default each Auto Scaling Group launches spot on the single `type` of its `runner_instance_*` input. A spot shortage in that one type and zone then means the group cannot start a Runner instance. Listing `instance_type_overrides` gives the group a mixed instances policy instead, so it can launch spot on whichever listed type has capacity at the best price:

```hcl
runner_instance_amd64 = {
  ami_id = "ami-0123456789abcdef0"
  type   = "m5d.xlarge"
  instance_type_overrides = [
    { instance_type = "c5ad.xlarge" },
    { instance_type = "c5d.xlarge" },
    { instance_type = "m5ad.xlarge" },
  ]
}
```

- The overrides keep the order given, and `type` is appended unless the list already names it.
- The policy's instances distribution is 100% spot (`on_demand_base_capacity = 0`, `on_demand_percentage_above_base_capacity = 0`). `spot_price`, when set, becomes its `spot_max_price`.
- `spot_allocation_strategy` picks how the group chooses among the listed types: `price-capacity-optimized` (the default) weighs price and the chance of interruption; `capacity-optimized` takes the pools least likely to be interrupted, whatever they cost, which suits long jobs a reclaim would kill; `capacity-optimized-prioritized` does the same but follows the overrides' order where it can; `lowest-price` takes the cheapest. It applies only to a group with overrides.
- The launch template then omits `instance_market_options`, because AWS refuses a launch template that requests spot itself as the template of a mixed instances policy.
- An empty list (the default) keeps the plain launch template, unchanged.

## Runner Pools

The per-architecture runners (`amd64`, `arm64`) cover the shared case. `runner_pools` adds more runners to the same Runner Manager, one `[[runners]]` entry each, for a class those do not cover: a privileged runner, a single-use one, one on a custom AMI or the instance executor. Each pool gets its own launch template, Auto Scaling group (`gitlab-runner-<key>-asg`) and token, and the Manager's IAM policy grants it exactly that group and that token. No second Manager is started.

```hcl
runner_pools = {
  e2e = {
    architecture = "amd64"
    executor     = "instance"
    ami_id       = "ami-0123456789abcdef0"
    privileged   = true
    token = {
      name   = aws_ssm_parameter.runner_registration_token["e2e"].name
      arn    = aws_ssm_parameter.runner_registration_token["e2e"].arn
      region = "us-west-2"
    }
    instance = {
      type      = "m8id.xlarge"
      user_data = file("${path.module}/e2e-user-data.sh")
    }
    autoscaler = {
      max_instances = 4
    }
  }
}
```

- **Executor defaults:** `instance` runs the job on the VM itself and defaults to `max_use_count = 1`, so every VM is single-use. `docker-autoscaler` keeps the per-architecture default of 10.
- **`privileged`:** with `docker-autoscaler` it sets `[runners.docker] privileged = true`; narrow it with `docker.allowed_privileged_images`. With `instance` it connects as `root` unless `connector.username` says otherwise.
- **`instance.user_data`:** goes on the pool's launch template as given. The instance executor needs `git`, the `gitlab-runner` binary (for artifacts and cache) and SSH through EC2 Instance Connect for the connector's user on the VM; install them here or bake them into the AMI.
- **Tokens:** each pool's token is checked against GitLab at the Manager's boot. Under `on_invalid_token = "skip"` (the default), a pool whose token is missing or invalid is left out of `config.toml` and the other runners start. Under `fail` the boot exits, as it does for the per-architecture runners. Tags and "run untagged jobs" belong to the runner's registration in GitLab, not to this module.
- **Changes replace the Manager:** adding, changing or removing a pool changes the Manager's user data, which replaces it once; jobs running on it at that moment are cut off. `runner_manager.maximum_concurrent_jobs` is global and shared by every runner, so raise it when adding pools.
- **No state moves:** the per-architecture resources keep their keys. With `runner_pools = {}` (the default) a plan shows no changes.

## Per-Job VM Classes (fleetci)

fleetci lets a job name the machine size it needs and get a VM of that size, through [fleetci](https://github.com/nesty92/fleetci). GitLab jobs pick a class with `extends:`, and GitHub Actions jobs with `runs-on:`. It is opt-in, for any docker-autoscaler runner you have: `runner_fleetci_amd64` or `runner_fleetci_arm64` for the main runners, `fleetci` for a pool in `runner_pools`. It changes one thing: the runner's `[runners.autoscaler]` uses fleeting-plugin-fleetci instead of fleeting-plugin-aws. The runner keeps its registration, token, tags, docker options and cache; nothing new is registered. Its own Auto Scaling group, with its autoscaler options and policy, becomes the class named by `class`, which is also the default, so a job that names no class runs where it ran before. Without `class`, that class is named after the group's instance type (its `type`, not the overrides): `<vCPUs>vcpu-<GiB>gb`, so `c7a.large` makes `2vcpu-4gb` (a size short of a whole GiB is named in MiB, `2vcpu-512mb`). `classes` adds one more group per class.

```hcl
runner_instance_amd64 = {
  ami_id                  = var.fleetci_ami_amd64 # a fleetci image, see below
  type                    = "c7a.large"
  instance_type_overrides = [{ instance_type = "c7i.large" }]
}
runner_autoscaler_options_amd64 = { max_instances = 4, capacity_per_instance = 1, max_use_count = 1 } # one job per VM, for github

runner_fleetci_amd64 = {
  class = "2vcpu-4gb"
  classes = {
    "1vcpu-2gb"  = { instance_types = ["c7a.medium"], max_instances = 6, ami_id = var.fleetci_ami_amd64 } # linters, PR title checks
    "8vcpu-16gb" = { instance_types = ["c7i.2xlarge", "c6i.2xlarge"], max_instances = 2, ami_id = var.fleetci_ami_amd64 }
  }
  github = {                     # optional
    repos = ["owner/name"]
    token = {                    # fine-grained: Actions read, Administration read and write
      name   = aws_ssm_parameter.fleetci_github_token.name
      arn    = aws_ssm_parameter.fleetci_github_token.arn
      region = "eu-north-1"
    }
  }
}
```

A pool takes the same block as `runner_pools.<key>.fleetci`, with the pool's `ami_id`, `instance`, `autoscaler` and `policy` as its own class.

Add the tag `fleetci` to that runner in GitLab. These class names are on fleetci's public GitLab template, so a project only includes it:

```yaml
include:
  - remote: https://raw.githubusercontent.com/nesty92/fleetci/v0.8.0/templates/gitlab-ci.yml

lint:
  extends: .fleetci-1vcpu-2gb
  script: make lint

build:
  extends: .fleetci-8vcpu-16gb   # or .fleetci for the default class
  script: make
```

For classes named otherwise, also commit the runner's `ci_include` from the `fleetci` output as `.gitlab/fleetci.yml`, which works alone too (`tofu output -json fleetci | jq -r .amd64.ci_include > .gitlab/fleetci.yml`). See [Picking a class on GitLab](https://github.com/nesty92/fleetci#picking-a-class-on-gitlab).

```yaml
# GitHub Actions
runs-on: fleetci-8vcpu-16gb      # or fleetci for the default class
# a PR title and description check: runs-on: fleetci-1vcpu-2gb
```

- **Reusing VMs is for GitLab only:** a class may keep a VM for several jobs (`capacity_per_instance`, `max_use_count`; for the runner's own class, its autoscaler options). A GitHub job runs its steps on the VM itself, so it could read or change another job's VM, and a runner with `github` is refused unless every class runs one job per VM. Note docker-autoscaler's default `max_use_count` is 10. To reuse VMs for GitLab and serve GitHub too, use two runners: one reusing (say the main runner), one single-use with `github` (say a pool). Single-use classes serve both forges safely, since every VM is removed after its job.
- **One group per class:** each extra class gets its own launch template and Auto Scaling group (`gitlab-runner-<runner>-<class>-asg`, such as `gitlab-runner-amd64-8vcpu-16gb-asg`), on spot, with no instance profile. They are covered by the Manager's IAM policy, like a pool's. VMs boot only when a job needs one; `policy` keeps some warm by time of day, as `runner_autoscaler_policy_amd64` does.
- **The VM image is baked:** `packer/fleetci/fleetci.pkr.hcl` builds one Ubuntu 24.04 AMI per architecture with Docker, libicu and actions/runner, and blocks job containers from reaching instance metadata. Nothing is installed at boot, so a VM is ready as soon as Docker answers. Keep `github_runner_version` equal to the image's `runner_version`; otherwise each GitHub job downloads the runner. `user_data` adds a boot script for anything the image lacks.
- **On the Manager:** the Manager downloads the fleetci release `fleetci_version`, checks it against the release's `checksums.txt`, and for each runner with fleetci writes `/etc/fleetci/<runner>.toml` (`amd64`, `arm64` or the pool's key) and links the plugin as `/usr/bin/fleeting-plugin-fleetci-<runner>`, which the runner's `config.toml` entry names. The entry keeps `runner_cache`, `job_variables` and `feature_flags`, and takes as many jobs at once as the runner's classes hold. `runner_manager.maximum_concurrent_jobs` is raised by the extra classes' share. Last it runs `fleetci check`, whose result is in the Manager's cloud-init log. Several runners may have fleetci, each with its own classes; a GitHub repo can be served by one of them only.
- **If fleetci's plugin dies:** gitlab-runner never starts a fleeting plugin again, so that runner would stop. A `fleetci-watchdog@<runner>` service restarts gitlab-runner once the runner's plugin has been gone for 30 s; that also ends the jobs of the Manager's other runners. `watchdog = false` leaves it out.
- **Non-burstable types:** T types (t3, t3a, t4g) launch in unlimited mode with no launch credits, so a CPU-bound job spends surplus credits, billed when the VM is terminated at $0.05 per vCPU-hour. On a t3.medium at full CPU that is about four times its spot price. Standard mode avoids the charge but starts a fresh VM with no credits, throttled to its baseline (20% of each vCPU on a t3.medium). The classes above use c7a, c7i and c6i; a T type suits only jobs that mostly wait.
- **Network:** every VM is new, so each job pulls its images and dependencies again. Through a NAT gateway that costs $0.046/GB processed (Stockholm) on top of the gateway's $0.046/hour, and a 1 GB pull then costs as much as the VM. `private_address_only = false` on a class in public subnets (see [Runner Subnets](#runner-subnets)) trades it for a public IPv4 at $0.005/hour per VM. Data leaving AWS costs $0.09/GB after the first 100 GB a month: artifacts, GitHub's `actions/cache` uploads, and registry pushes. Downloads into AWS are free.
- **Caches:** GitLab jobs use `runner_cache` like the other runners. An S3 gateway endpoint in the VPC keeps that traffic off the NAT and free; S3 storage is $0.023/GB-month. GitHub jobs keep `actions/cache` on GitHub, so restores are free downloads and saves are egress. Images used by every job can be pre-pulled into the class image in `packer/fleetci/fleetci-vm.sh`, so no job downloads them.
- **Spot reclaims:** fleetci watches each class's VMs for Spot interruption notices and stops sending them jobs (`reclaim.watch`, on by default). `reclaim = { rebalance = true }` also drains a VM on an EC2 rebalance recommendation, which comes earlier than the two-minute notice; the group then replaces it. Both are written for each of the runner's classes.
- **Job sizing:** fleetci records each job's CPU, memory and I/O pressure and peaks, and says whether its class fit (`fleetci usage` on the Manager reads it, per job). Each runner keeps that record in `/var/lib/fleetci/<runner>/usage.jsonl` on the Manager, and a new Manager starts without it. The module doesn't copy it anywhere: to keep it across Managers, back it up yourself. From fleetci 0.9.0 it is a SQLite database; copy it with `sqlite3 <file> ".backup <copy>"`, not `cp`, while fleetci runs.
- **Metrics:** `runner_manager.metrics` runs a Prometheus agent on the Manager that scrapes gitlab-runner (its `prometheus_listen_address`, or `127.0.0.1:9252`), each fleetci (`metrics_listen`, or a port of its own from `127.0.0.1:9483`) and itself, and remote-writes to `remote_write.url`, signed with SigV4 when `sigv4_region` is set (Amazon Managed Service for Prometheus); `workspace_arn` grants the Manager `aps:RemoteWrite` on it. Series carry `runner_manager` and `external_labels`, and fleetci's a `runner` label. fleetci serves per-class job sizing (`fleetci_job_fit_total`, `fleetci_job_outgrowing_total`, and the `fleetci_job_*_wait_ratio` and `*_peak_ratio` histograms); its `docs/grafana/fleetci-fleet.json` dashboard has a row for them.
- **Changes replace the Manager,** as a pool change does.
- **Turning it off:** remove the block; the runner goes back to fleeting-plugin-aws on its own group, and the extra groups are destroyed. Keeping the fleetci image works with `username = "ubuntu"` in its connector options.

How this compares with GitHub-hosted runners on 104M real jobs, network included: [fleetci cost comparison](https://github.com/nesty92/fleetci/blob/main/docs/cost.md).

## Runner Subnets

The Manager and the runners launch into `aws_subnet_ids` unless told otherwise. `runner_instance_amd64` and `runner_instance_arm64` take an optional `subnet_ids` that moves that architecture's Auto Scaling group to other subnets, as a runner pool's `instance.subnet_ids` does; left unset, nothing changes. The Manager always stays in the first of `aws_subnet_ids`.

```hcl
runner_instance_amd64 = {
  ami_id               = var.runner_ami_amd64
  subnet_ids           = module.vpc.public_subnets
  private_address_only = false
}
```

- **Public subnets without a NAT gateway:** put the runners in public subnets with `private_address_only = false`, so each instance gets a public IPv4 and reaches the internet through the internet gateway rather than a NAT gateway, and keep the Manager private. The Manager still connects to the instances over their private addresses (the connector's `use_external_addr` stays `false`), and the runner security group admits nothing but the Manager, so the instances accept no connection from the internet.
- **An instance in a public subnet with no public IP has no internet access:** the internet gateway forwards only instances that hold a public address.
- **Changing it** updates the Auto Scaling group in place; instances already running stay where they are until they are replaced.

## Shared Cache

Each runner VM keeps its cache on its own disk, so a fresh or replaced VM starts empty and every job on it downloads its dependencies again. `runner_cache` gives every runner, the pools included, one `[runners.cache]` in S3 instead. The Manager signs each cache upload and download with its own role (`AuthenticationType = "iam"`), so the instances and the jobs hold no credential, and the module grants that role `s3:GetObject` and `s3:PutObject` under the cache's path only.

```hcl
runner_cache = {
  path                      = "jobs"
  max_uploaded_archive_size = 2147483648
  s3 = {
    bucket_name = aws_s3_bucket.runner_cache.id
    dual_stack  = false
  }
}
```

- **The bucket is yours, and so is its cleanup.** The module creates no bucket. Give it a lifecycle rule that expires objects some days after they were last written: a cache a job still uses is written again by the jobs that update it, so the rule removes only caches nobody writes any more. Also abort incomplete multipart uploads, and block public access.
- **`max_uploaded_archive_size`** caps a single cache archive, in bytes. A job whose archive is larger skips the upload and keeps going. 0, the default, sets no limit.
- **`shared`** (default `true`) is one cache for all the runners, keyed by project and cache key. `false` gives each runner its own.
- **Traffic:** from a VPC with an S3 gateway endpoint, the cache moves over the endpoint instead of a NAT gateway. Set `dual_stack = false` if your route tables send only S3's IPv4 ranges to it.
- **A cache miss is a 404:** the module also lets the Manager list the bucket (under the path, when one is set), so S3 answers a missing cache with 404 instead of a 403 the runner logs as `AccessDenied`.
- **Instance pools need an absolute `builds_dir` and `cache_dir`:** the instance executor's defaults are relative. With a relative builds directory the runner resolves the cache upload's temporary files against the project directory, so the upload fails with `gitlab_runner_cache_env: No such file or directory`; with an absolute builds directory and a relative cache directory it skips the cache (`inability to make the cache file path relative to the build directory`). Give such a pool both, for example `builds_dir = "/root/builds"` and `cache_dir = "/root/cache"`, which the module requires together.
- **Changes replace the Manager**, as with runner pools: the cache settings live in its user data.

## Replacing the Runner Manager

The Manager runs in an Auto Scaling group of one, `gitlab-runner-manager-<environment>`. A change to its AMI or user data is a new launch template version, which starts an instance refresh. Changes to `job_variables`, the runner pools, the cache and anything else in `config.toml` are such changes. `runner_manager.replacement` says how the new Manager takes over.

### `blue_green` (the default)

No job is interrupted and no job waits. It follows GitLab's own fleet, where a new set of runner managers starts before the old one is drained, and [GitLab Runner's advice](https://docs.gitlab.com/runner/executors/docker_autoscaler/) not to share an instance group between runner managers.

- **Every instance group exists twice.** Each architecture's runner, each pool and each fleetci class has a blue group (`gitlab-runner-<key>-asg`, the name it had before) and a green one (`gitlab-runner-<key>-asg-green`). A color's groups are empty while no Manager uses them.
- **A Manager claims a color at boot.** It takes the color no other running Manager of its group holds and tags itself with it (`gitlab-runner-color`). Then its `config.toml`, its fleetci configs and its metrics' `runner_manager_color` label name that color. A Manager in the group without the tag holds blue.
- **The new Manager starts first.** The refresh keeps the old Manager in service (`min_healthy_percentage = 100`) and launches the new one next to it (`max_healthy_percentage = 200`). A launch lifecycle hook keeps the new Manager out of service until its user data has started gitlab-runner. It takes jobs from then on.
- **The old Manager drains.** A terminate lifecycle hook holds it while a drain service on it does three things:
  1. It stops the fleetci watchdogs.
  2. It stops gitlab-runner, which systemd does with `SIGQUIT` to the runner alone (`KillMode=mixed`). The runner takes no more jobs, finishes its running ones and exits. The fleeting plugins stay up until then.
  3. It completes the hook, recording a heartbeat every minute until then.

  With `delete_instances_on_shutdown`, the runner deletes its color's instances after its last job, so the next Manager finds that color empty. fleetci up to 0.10.1 leaves a class's instances running if one of them is still booting at that moment. They then run, and cost, until the next Manager that takes the color removes them.
- **`drain_timeout`** (default 7200 s, at most 28800) is systemd's `TimeoutStopSec`: a runner still draining by then is killed and its remaining jobs fail. A new Manager waits up to `drain_timeout` + 10 minutes for a free color, then takes blue.
- **An unhealthy Manager** is replaced the same way, new one first.
- **While both Managers run**, each has its own `concurrent` and its own color's `max_instances`, so the runners may hold up to twice their usual instances.

Log lines to alert on, in the Manager's user data log (`/var/log/cloud-init-output.log`) and the journal of `gitlab-runner-drain`:

| Line | Meaning |
|---|---|
| `waiting for a free color: blue and green are both held` | A third Manager started while two run: it waits for one to finish draining. |
| `no free color after <n>s; taking blue` | It stopped waiting. Blue's instances are removed at startup, with any jobs on them. |
| `could not tag this Manager <color>` | A Manager starting next may take the same color. |
| `could not complete the terminate lifecycle action` | The hook ends by itself after its 300 s heartbeat timeout. |

An Auto Scaling activity `Abandoned` for a launch means a new Manager never started its runner within `launch_timeout`. The group then tries another one, and the refresh fails if none starts. The old Manager stays in service. `/var/log/gitlab-runner-launch-hook.log` on the new Manager says when its time ran out.

### `replace`

The old Manager is terminated first, and the new one starts after it. The old Manager's running jobs are lost (`retry: when: runner_system_failure` takes them again). Jobs wait while no Manager runs. There is one color. Stopping gitlab-runner is still the graceful `SIGQUIT`, but EC2 gives a terminating instance only a few minutes.

### Switching between the two

- **To `blue_green`:** the old Manager drains as in any other replacement, so no job is lost.
- **To `replace`:** the apply removes the green groups at once. If the Manager runs green, its running jobs are lost, as with every replacement in this mode.

### Replacing the Manager by hand

```bash
aws autoscaling start-instance-refresh --auto-scaling-group-name "$(terraform output -raw runner_manager_asg_name)"
```

### fleetci's GitHub jobs during a handover

fleetci serves GitHub jobs from inside its fleeting plugin, which gitlab-runner stops only when it exits. So a draining Manager goes on taking GitHub jobs until its last GitLab job is done, and the GitHub jobs it runs at that moment are stopped. While both Managers run, both may start a runner for the same queued GitHub job. GitHub gives the job to one of them; the other takes another queued job or is removed after fleetci's idle timeout (10 minutes).

## Upgrading from 4.x

- The Manager is an Auto Scaling group with a launch template instead of an `aws_instance`. The first apply replaces it the old way, a last time: the new Manager removes the old one's instances when it starts, so their jobs fail. Apply when no jobs run.
- `runner_manager_id` is gone. `runner_manager_asg_name` names the Manager's group.
- With the default `blue_green`, the apply adds a green group next to every instance group. Set `runner_manager.replacement = "replace"` to keep one.
- The AWS provider must be 5.32 or later.

## Upgrading from 2.0.x

The runner and manager security groups no longer have inline `ingress` and `egress` blocks. Every rule is now a standalone `aws_vpc_security_group_ingress_rule` or `aws_vpc_security_group_egress_rule` resource. With inline rules, the manager's egress to the runner security group would form a cycle with the runner's ingress from the manager security group.

`moved` cannot carry an inline rule into a standalone resource. Dropping the inline blocks doesn't delete the rules either: the security group treats missing blocks as rules it doesn't manage. So on an existing deployment:

1. **Import the rules that already exist** before the first apply. Otherwise creating them fails with `InvalidPermission.Duplicate`. Add `import` blocks in the root module, and look up the `sgr-` IDs with `aws ec2 describe-security-group-rules --filters Name=group-id,Values=<security group id>`:

   ```hcl
   import {
     to = module.<name>.aws_vpc_security_group_ingress_rule.runner_from_manager["SSH"]
     id = "sgr-..."
   }
   import {
     to = module.<name>.aws_vpc_security_group_ingress_rule.runner_from_manager["WinRM"]
     id = "sgr-..."
   }
   import {
     to = module.<name>.aws_vpc_security_group_egress_rule.runner
     id = "sgr-..."
   }
   import {
     to = module.<name>.aws_vpc_security_group_egress_rule.runner_manager_to_internet["https"]
     id = "sgr-..."
   }
   import {
     to = module.<name>.aws_vpc_security_group_egress_rule.runner_manager_to_internet["dns"]
     id = "sgr-..."
   }
   ```

   Deployments still on 1.x have no 443/tcp or 53/udp rule on the manager. They import only the three runner rules.
2. **Revoke rules the module no longer declares.** The main one is the all-traffic egress that 1.x gave the manager. These rules stay in place and unmanaged until you remove them by hand.
3. **Include the rule resources in a targeted apply.** The rule resources are not dependencies of the manager instance, so `-target` on the instance leaves them out. Target `module.<name>` instead.

Imported rules are updated in place, and new rules are added next to the existing ones, so manager-to-runner traffic is not interrupted. Still apply with no jobs running: a change to the ASG tags triggers an instance refresh, and a change to the manager's user data replaces the manager.

The runner ASGs now protect new instances from scale-in, which fleeting-plugin-aws requires. Only instances launched after the apply are protected. Instances that were already running keep no protection until the plugin retires them.

Deployments upgrading from 1.x also remove `aws_azs`, which 2.0.0 dropped.

## AMI Preparation

This module requires pre-configured AMI IDs for runner instances. You must provide AMI IDs via `runner_instance_amd64.ami_id` and/or `runner_instance_arm64.ami_id` variables depending on which architectures you're using.

**Build AMIs using Packer** (recommended):

```bash
cd packer
packer init .
packer build -var="vpc_id=vpc-xxxxx" -var="subnet_id=subnet-xxxxx" image.pkr.hcl
```

This builds both AMD64 and ARM64 AMIs with Docker pre-installed. fleetci's classes take their own image, built the same way from its own directory:

```bash
cd packer/fleetci
packer init .
packer build -var="vpc_id=vpc-xxxxx" -var="subnet_id=subnet-xxxxx" .
```

Use the AMI IDs from the output in your Terraform configuration:

```hcl
runner_instance_amd64 = {
  ami_id = "ami-0123456789abcdef0"
  # ... other configuration
}
```

For detailed AMI requirements, build instructions, and troubleshooting, see the [Packer documentation](./packer/Readme.md).

## License

This module is licensed under the Apache License. See the [LICENSE](./LICENSE) file for more details.
<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 5.32 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 5.32 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_autoscaling_group.gitlab_runner_instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/autoscaling_group) | resource |
| [aws_autoscaling_group.runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/autoscaling_group) | resource |
| [aws_autoscaling_lifecycle_hook.runner_manager_drained](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/autoscaling_lifecycle_hook) | resource |
| [aws_iam_instance_profile.runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.ecr_job_images](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.gitlab_runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.metrics_remote_write](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.runner_cache](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.runner_manager_lifecycle](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.ssm_read_runner_tokens](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.runner_manager_ssm_managed_instance_core](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_launch_template.gitlab_runner_instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/launch_template) | resource |
| [aws_launch_template.runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/launch_template) | resource |
| [aws_security_group.runner](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.runner_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.runner](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.runner_manager_to_internet](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.runner_manager_to_runner](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.runner_from_manager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_ami.amazon_linux_2](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_ec2_instance_type.fleetci_unnamed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ec2_instance_type) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_architectures"></a> [architectures](#input\_architectures) | The architectures that the Runner will support (e.g., arm64, amd64). Each specified architecture requires its corresponding runner\_instance configuration. | `list(string)` | n/a | yes |
| <a name="input_aws_subnet_ids"></a> [aws\_subnet\_ids](#input\_aws\_subnet\_ids) | n/a | `list(string)` | n/a | yes |
| <a name="input_aws_vpc_id"></a> [aws\_vpc\_id](#input\_aws\_vpc\_id) | n/a | `string` | n/a | yes |
| <a name="input_ecr_job_images"></a> [ecr\_job\_images](#input\_ecr\_job\_images) | Lets jobs on the docker-autoscaler runners use images from this account's ECR with no login in CI. The Manager installs<br/>amazon-ecr-credential-helper and signs each pull with its own role; the instances need no ECR access, since the layers<br/>come from S3 URLs the registry hands out.<br/><br/>repository\_arns = The ECR repositories (wildcards allowed) a job may pull its image and services from.<br/>pull\_through\_cache\_arns = Pull-through cache repositories. A job may pull from them too, and its first pull of an<br/>                          image may create the repository and copy the image from the upstream. | <pre>object({<br/>    repository_arns         = list(string)<br/>    pull_through_cache_arns = optional(list(string), [])<br/>  })</pre> | `null` | no |
| <a name="input_environment"></a> [environment](#input\_environment) | A name that identifies the environment, used as a prefix for tagging resources | `string` | n/a | yes |
| <a name="input_fleetci_version"></a> [fleetci\_version](#input\_fleetci\_version) | fleetci release the Manager installs when a runner has fleetci (https://github.com/nesty92/fleetci/releases). | `string` | `"0.8.0"` | no |
| <a name="input_fleeting_plugin_aws_version"></a> [fleeting\_plugin\_aws\_version](#input\_fleeting\_plugin\_aws\_version) | The version of the AWS Fleeting plugin to install. | `string` | n/a | yes |
| <a name="input_gitlab_instance_url"></a> [gitlab\_instance\_url](#input\_gitlab\_instance\_url) | The URL of the GitLab instance | `string` | `"https://gitlab.com"` | no |
| <a name="input_gitlab_runner_version"></a> [gitlab\_runner\_version](#input\_gitlab\_runner\_version) | The version of the GitLab Runner to install. | `string` | n/a | yes |
| <a name="input_job_variables"></a> [job\_variables](#input\_job\_variables) | Variables set on every job the runners take, through each [[runners]] entry's environment. The runner, not GitLab,<br/>expands image and services names, so these can name a job's image: image: $DOCKER\_HUB\_CACHE/library/golang:1.25.<br/>A CI/CD variable of the same name, from the project, the group or .gitlab-ci.yml, wins over these. | `map(string)` | `{}` | no |
| <a name="input_runner_autoscaler_options_amd64"></a> [runner\_autoscaler\_options\_amd64](#input\_runner\_autoscaler\_options\_amd64) | Options added to the [runners.autoscaler] section of config.toml to configure the Runner Autoscaler. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html#the-runnersautoscaler-section<br/><br/>    capacity\_per\_instance = The number of jobs that can be executed concurrently by a single instance.<br/>    max\_use\_count = The maximum number of times an instance can be used before it is scheduled for removal.<br/>    max\_instances = The maximum number of instances that are allowed, this is regardless of the instance state (pending, running, deleting). Default: 0 (unlimited).<br/><br/>    The fleeting-plugin-aws is the only supported plugin.<br/><br/>    Default values if the option is not given:<br/>      capacity\_per\_instance = 1<br/>      max\_use\_count = 10<br/>      max\_instances = 2 | <pre>object({<br/>    capacity_per_instance = optional(number)<br/>    max_use_count         = optional(number)<br/>    max_instances         = optional(number)<br/>  })</pre> | <pre>{<br/>  "capacity_per_instance": 1,<br/>  "max_instances": 2,<br/>  "max_use_count": 10<br/>}</pre> | no |
| <a name="input_runner_autoscaler_options_arm64"></a> [runner\_autoscaler\_options\_arm64](#input\_runner\_autoscaler\_options\_arm64) | Options added to the [runners.autoscaler] section of config.toml to configure the Runner Autoscaler. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html#the-runnersautoscaler-section<br/><br/>    capacity\_per\_instance = The number of jobs that can be executed concurrently by a single instance.<br/>    max\_use\_count = The maximum number of times an instance can be used before it is scheduled for removal.<br/>    max\_instances = The maximum number of instances that are allowed, this is regardless of the instance state (pending, running, deleting). Default: 0 (unlimited).<br/><br/>    The fleeting-plugin-aws is the only supported plugin.<br/><br/>    Default values if the option is not given:<br/>      capacity\_per\_instance = 1<br/>      max\_use\_count = 10<br/>      max\_instances = 2 | <pre>object({<br/>    capacity_per_instance = optional(number)<br/>    max_use_count         = optional(number)<br/>    max_instances         = optional(number)<br/>  })</pre> | <pre>{<br/>  "capacity_per_instance": 1,<br/>  "max_instances": 2,<br/>  "max_use_count": 10<br/>}</pre> | no |
| <a name="input_runner_autoscaler_plugin_connector_options_amd64"></a> [runner\_autoscaler\_plugin\_connector\_options\_amd64](#input\_runner\_autoscaler\_plugin\_connector\_options\_amd64) | Options added to the [runners.autoscaler.connector\_config] section of config.toml to configure the Runner Plugin Connector. For<br/>    details check https://gitlab.com/gitlab-org/fleeting/plugins/aws | <pre>object({<br/>    os                     = optional(string, "linux")<br/>    arch                   = optional(string)<br/>    protocol               = optional(string)<br/>    username               = optional(string)<br/>    password               = optional(string)<br/>    key_path               = optional(string)<br/>    use_static_credentials = optional(bool, false)<br/>    keepalive              = optional(string)<br/>    timeout                = optional(string)<br/>    use_external_addr      = optional(bool, false)<br/>  })</pre> | <pre>{<br/>  "arch": "amd64"<br/>}</pre> | no |
| <a name="input_runner_autoscaler_plugin_connector_options_arm64"></a> [runner\_autoscaler\_plugin\_connector\_options\_arm64](#input\_runner\_autoscaler\_plugin\_connector\_options\_arm64) | Options added to the [runners.autoscaler.connector\_config] section of config.toml to configure the Runner Plugin Connector. For<br/>    details check https://gitlab.com/gitlab-org/fleeting/plugins/aws | <pre>object({<br/>    os                     = optional(string, "linux")<br/>    arch                   = optional(string)<br/>    protocol               = optional(string)<br/>    username               = optional(string)<br/>    password               = optional(string)<br/>    key_path               = optional(string)<br/>    use_static_credentials = optional(bool, false)<br/>    keepalive              = optional(string)<br/>    timeout                = optional(string)<br/>    use_external_addr      = optional(bool, false)<br/>  })</pre> | <pre>{<br/>  "arch": "arm64"<br/>}</pre> | no |
| <a name="input_runner_autoscaler_plugin_options_amd64"></a> [runner\_autoscaler\_plugin\_options\_amd64](#input\_runner\_autoscaler\_plugin\_options\_amd64) | Options added to the [runners.autoscaler.plugin\_config] section of config.toml to configure the Runner Plugin. For<br/>    details check https://gitlab.com/gitlab-org/fleeting/plugins/aws<br/><br/>    auto\_scaling\_group\_name Will be set to the value of the corresponding Arch | <pre>object({<br/>    profile_name     = optional(string)<br/>    config_file      = optional(string)<br/>    credentials_file = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_runner_autoscaler_plugin_options_arm64"></a> [runner\_autoscaler\_plugin\_options\_arm64](#input\_runner\_autoscaler\_plugin\_options\_arm64) | Options added to the [runners.autoscaler.plugin\_config] section of config.toml to configure the Runner Plugin. For<br/>    details check https://gitlab.com/gitlab-org/fleeting/plugins/aws<br/><br/>    auto\_scaling\_group\_name Will be set to the value of the corresponding Arch | <pre>object({<br/>    profile_name     = optional(string)<br/>    config_file      = optional(string)<br/>    credentials_file = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_runner_autoscaler_policy_amd64"></a> [runner\_autoscaler\_policy\_amd64](#input\_runner\_autoscaler\_policy\_amd64) | Options added to the [runners.autoscaler.policy] section of config.toml to configure the Runner Autoscaler Policy. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html#the-runnersautoscalerpolicy-section<br/><br/>    Default values if the option is not given:<br/>      idle\_count = 0<br/>      idle\_time = "30m" | <pre>list(object({<br/>    periods            = optional(list(string))<br/>    timezone           = optional(string)<br/>    idle_count         = optional(number)<br/>    idle_time          = optional(string)<br/>    scale_factor       = optional(number)<br/>    scale_factor_limit = optional(number)<br/>  }))</pre> | <pre>[<br/>  {<br/>    "idle_count": 0,<br/>    "idle_time": "30m"<br/>  }<br/>]</pre> | no |
| <a name="input_runner_autoscaler_policy_arm64"></a> [runner\_autoscaler\_policy\_arm64](#input\_runner\_autoscaler\_policy\_arm64) | Options added to the [runners.autoscaler.policy] section of config.toml to configure the Runner Autoscaler Policy. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html#the-runnersautoscalerpolicy-section<br/><br/>    Default values if the option is not given:<br/>      idle\_count = 0<br/>      idle\_time = "30m" | <pre>list(object({<br/>    periods            = optional(list(string))<br/>    timezone           = optional(string)<br/>    idle_count         = optional(number)<br/>    idle_time          = optional(string)<br/>    scale_factor       = optional(number)<br/>    scale_factor_limit = optional(number)<br/>  }))</pre> | <pre>[<br/>  {<br/>    "idle_count": 0,<br/>    "idle_time": "30m"<br/>  }<br/>]</pre> | no |
| <a name="input_runner_cache"></a> [runner\_cache](#input\_runner\_cache) | A cache that the jobs of every runner share ([runners.cache]). Null keeps each instance's local cache. The backend<br/>is S3, the one this AWS module can grant its own role to: the Manager signs every upload and download with that<br/>role, so neither the instances nor the jobs hold a credential. The bucket is the consumer's, and so is its cleanup:<br/>give it a lifecycle rule that expires caches no job has written for a while.<br/><br/>path                      = A prefix every cache key is written under. Empty writes at the bucket's root.<br/>shared                    = One cache for all the runners, rather than one per runner. Defaults to true.<br/>max\_uploaded\_archive\_size = The largest cache archive a job may upload, in bytes. A larger one is not uploaded.<br/>                            0 sets no limit.<br/>s3 = {<br/>  bucket\_name                   = The S3 bucket the caches are kept in.<br/>  bucket\_region                 = The bucket's region. Defaults to the module's region.<br/>  server\_side\_encryption        = "S3", "KMS" or "DSSE-KMS". Null leaves it to the bucket's default encryption.<br/>  server\_side\_encryption\_key\_id = The KMS key ARN for "KMS" or "DSSE-KMS". The Manager's role may use it.<br/>  dual\_stack                    = Use S3's dual-stack endpoint, the runner's default. false keeps the jobs on the<br/>                                  regional IPv4 endpoint.<br/>} | <pre>object({<br/>    path                      = optional(string, "")<br/>    shared                    = optional(bool, true)<br/>    max_uploaded_archive_size = optional(number, 0)<br/>    s3 = object({<br/>      bucket_name                   = string<br/>      bucket_region                 = optional(string)<br/>      server_side_encryption        = optional(string)<br/>      server_side_encryption_key_id = optional(string)<br/>      dual_stack                    = optional(bool)<br/>    })<br/>  })</pre> | `null` | no |
| <a name="input_runner_docker_options_amd64"></a> [runner\_docker\_options\_amd64](#input\_runner\_docker\_options\_amd64) | Options added to the [runners.docker] section of config.toml to configure the Docker container of the Runner Worker. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html<br/><br/>    Default values if the option is not given:<br/>      disable\_cache = "false"<br/>      image         = "busybox:latest"<br/>      privileged    = "false"<br/>      pull\_policy   = "always"<br/>      shm\_size      = 0<br/>      tls\_verify    = "false"<br/>      volumes       = "/cache" | <pre>object({<br/>    allowed_images                   = optional(list(string))<br/>    allowed_privileged_images        = optional(list(string))<br/>    allowed_pull_policies            = optional(list(string))<br/>    allowed_services                 = optional(list(string))<br/>    allowed_privileged_services      = optional(list(string))<br/>    cache_dir                        = optional(string)<br/>    cap_add                          = optional(list(string))<br/>    cap_drop                         = optional(list(string))<br/>    cpuset_cpus                      = optional(string)<br/>    cpu_shares                       = optional(number)<br/>    cpus                             = optional(string)<br/>    devices                          = optional(list(string))<br/>    device_cgroup_rules              = optional(list(string))<br/>    disable_cache                    = optional(bool, false)<br/>    disable_entrypoint_overwrite     = optional(bool)<br/>    dns                              = optional(list(string))<br/>    dns_search                       = optional(list(string))<br/>    extra_hosts                      = optional(list(string))<br/>    gpus                             = optional(string)<br/>    group_add                        = optional(list(string))<br/>    helper_image                     = optional(string)<br/>    helper_image_flavor              = optional(string)<br/>    helper_image_autoset_arch_and_os = optional(bool)<br/>    host                             = optional(string)<br/>    hostname                         = optional(string)<br/>    image                            = optional(string, "busybox:latest")<br/>    links                            = optional(list(string))<br/>    memory                           = optional(string)<br/>    memory_swap                      = optional(string)<br/>    memory_reservation               = optional(string)<br/>    network_mode                     = optional(string)<br/>    mac_address                      = optional(string)<br/>    oom_kill_disable                 = optional(bool)<br/>    oom_score_adjust                 = optional(number)<br/>    privileged                       = optional(bool, false)<br/>    services_privileged              = optional(string)<br/>    pull_policy                      = optional(list(string), ["always"])<br/>    runtime                          = optional(string)<br/>    isolation                        = optional(string)<br/>    security_opt                     = optional(list(string))<br/>    shm_size                         = optional(number, 0)<br/>    sysctls                          = optional(map(string))<br/>    tls_cert_path                    = optional(string)<br/>    tls_verify                       = optional(bool, false)<br/>    user                             = optional(string)<br/>    userns_mode                      = optional(string)<br/>    ulimit                           = optional(list(string))<br/>    volumes                          = optional(list(string), [])<br/>    volumes_from                     = optional(list(string))<br/>    volume_driver                    = optional(string)<br/>    wait_for_services_timeout        = optional(number)<br/>    container_labels                 = optional(map(string))<br/>    services_limit                   = optional(number)<br/>    service_cpuset_cpus              = optional(string)<br/>    service_cpu_shares               = optional(number)<br/>    service_cpus                     = optional(string)<br/>    service_memory                   = optional(string)<br/>    service_memory_swap              = optional(string)<br/>    service_memory_reservation       = optional(string)<br/>  })</pre> | <pre>{<br/>  "disable_cache": false,<br/>  "image": "busybox:latest",<br/>  "privileged": false,<br/>  "pull_policies": [<br/>    "always"<br/>  ],<br/>  "shm_size": 0,<br/>  "tls_verify": false,<br/>  "volumes": [<br/>    "/cache"<br/>  ]<br/>}</pre> | no |
| <a name="input_runner_docker_options_arm64"></a> [runner\_docker\_options\_arm64](#input\_runner\_docker\_options\_arm64) | Options added to the [runners.docker] section of config.toml to configure the Docker container of the Runner Worker. For<br/>    details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html<br/><br/>    Default values if the option is not given:<br/>      disable\_cache = false<br/>      image         = "busybox:latest"<br/>      privileged    = false<br/>      pull\_policy   = "always"<br/>      shm\_size      = 0<br/>      tls\_verify    = false<br/>      volumes       = "/cache" | <pre>object({<br/>    allowed_images                   = optional(list(string))<br/>    allowed_privileged_images        = optional(list(string))<br/>    allowed_pull_policies            = optional(list(string))<br/>    allowed_services                 = optional(list(string))<br/>    allowed_privileged_services      = optional(list(string))<br/>    cache_dir                        = optional(string)<br/>    cap_add                          = optional(list(string))<br/>    cap_drop                         = optional(list(string))<br/>    cpuset_cpus                      = optional(string)<br/>    cpu_shares                       = optional(number)<br/>    cpus                             = optional(string)<br/>    devices                          = optional(list(string))<br/>    device_cgroup_rules              = optional(list(string))<br/>    disable_cache                    = optional(bool, false)<br/>    disable_entrypoint_overwrite     = optional(bool)<br/>    dns                              = optional(list(string))<br/>    dns_search                       = optional(list(string))<br/>    extra_hosts                      = optional(list(string))<br/>    gpus                             = optional(string)<br/>    group_add                        = optional(list(string))<br/>    helper_image                     = optional(string)<br/>    helper_image_flavor              = optional(string)<br/>    helper_image_autoset_arch_and_os = optional(bool)<br/>    host                             = optional(string)<br/>    hostname                         = optional(string)<br/>    image                            = optional(string, "busybox:latest")<br/>    links                            = optional(list(string))<br/>    memory                           = optional(string)<br/>    memory_swap                      = optional(string)<br/>    memory_reservation               = optional(string)<br/>    network_mode                     = optional(string)<br/>    mac_address                      = optional(string)<br/>    oom_kill_disable                 = optional(bool)<br/>    oom_score_adjust                 = optional(number)<br/>    privileged                       = optional(bool, false)<br/>    services_privileged              = optional(string)<br/>    pull_policy                      = optional(list(string), ["always"])<br/>    runtime                          = optional(string)<br/>    isolation                        = optional(string)<br/>    security_opt                     = optional(list(string))<br/>    shm_size                         = optional(number, 0)<br/>    sysctls                          = optional(map(string))<br/>    tls_cert_path                    = optional(string)<br/>    tls_verify                       = optional(bool, false)<br/>    user                             = optional(string)<br/>    userns_mode                      = optional(string)<br/>    ulimit                           = optional(list(string))<br/>    volumes                          = optional(list(string), [])<br/>    volumes_from                     = optional(list(string))<br/>    volume_driver                    = optional(string)<br/>    wait_for_services_timeout        = optional(number)<br/>    container_labels                 = optional(map(string))<br/>    services_limit                   = optional(number)<br/>    service_cpuset_cpus              = optional(string)<br/>    service_cpu_shares               = optional(number)<br/>    service_cpus                     = optional(string)<br/>    service_memory                   = optional(string)<br/>    service_memory_swap              = optional(string)<br/>    service_memory_reservation       = optional(string)<br/>  })</pre> | <pre>{<br/>  "disable_cache": false,<br/>  "image": "busybox:latest",<br/>  "privileged": false,<br/>  "pull_policies": [<br/>    "always"<br/>  ],<br/>  "shm_size": 0,<br/>  "tls_verify": false,<br/>  "volumes": [<br/>    "/cache"<br/>  ]<br/>}</pre> | no |
| <a name="input_runner_fleetci_amd64"></a> [runner\_fleetci\_amd64](#input\_runner\_fleetci\_amd64) | Opt-in per-job VM classes with fleetci (https://github.com/nesty92/fleetci) on runner-amd64, as<br/>runner\_pools.<key>.fleetci does for a pool (see its description). The runner keeps its token, tags, docker options<br/>and cache; only its [runners.autoscaler] changes, from fleeting-plugin-aws to fleeting-plugin-fleetci. Its own Auto<br/>Scaling group, with runner\_autoscaler\_options\_amd64 and runner\_autoscaler\_policy\_amd64, becomes the class named by<br/>`class`; runner\_instance\_amd64.ami\_id must then be a fleetci image. Extra classes get groups named<br/>gitlab-runner-amd64-<class>-asg. With github, set runner\_autoscaler\_options\_amd64 to capacity\_per\_instance = 1<br/>and max\_use\_count = 1: its default max\_use\_count is 10, which reuses VMs. | <pre>object({<br/>    class           = optional(string)<br/>    acquire_timeout = optional(string)<br/>    classes = optional(map(object({<br/>      architecture             = optional(string, "amd64")<br/>      instance_types           = list(string)<br/>      max_instances            = optional(number, 4)<br/>      capacity_per_instance    = optional(number, 1)<br/>      max_use_count            = optional(number, 1)<br/>      ami_id                   = string<br/>      user_data                = optional(string)<br/>      username                 = optional(string, "ubuntu")<br/>      volume_size              = optional(number, 30)<br/>      acquire_timeout          = optional(string)<br/>      subnet_ids               = optional(list(string))<br/>      private_address_only     = optional(bool, true)<br/>      spot_allocation_strategy = optional(string, "price-capacity-optimized")<br/>      policy = optional(list(object({<br/>        periods            = optional(list(string))<br/>        timezone           = optional(string)<br/>        idle_count         = optional(number)<br/>        idle_time          = optional(string)<br/>        scale_factor       = optional(number)<br/>        scale_factor_limit = optional(number)<br/>      })), [])<br/>    })), {})<br/>    github = optional(object({<br/>      repos = list(string)<br/>      token = object({<br/>        name   = string<br/>        arn    = string<br/>        region = string<br/>      })<br/>    }))<br/>    github_runner_version = optional(string, "2.338.2")<br/>    watchdog              = optional(bool, true)<br/>    metrics_listen        = optional(string)<br/>    reclaim = optional(object({<br/>      watch     = optional(bool, true)<br/>      rebalance = optional(bool, false)<br/>    }), {})<br/>  })</pre> | `null` | no |
| <a name="input_runner_fleetci_arm64"></a> [runner\_fleetci\_arm64](#input\_runner\_fleetci\_arm64) | Opt-in per-job VM classes with fleetci (https://github.com/nesty92/fleetci) on runner-arm64, as<br/>runner\_pools.<key>.fleetci does for a pool (see its description). The runner keeps its token, tags, docker options<br/>and cache; only its [runners.autoscaler] changes, from fleeting-plugin-aws to fleeting-plugin-fleetci. Its own Auto<br/>Scaling group, with runner\_autoscaler\_options\_arm64 and runner\_autoscaler\_policy\_arm64, becomes the class named by<br/>`class`; runner\_instance\_arm64.ami\_id must then be a fleetci image. Extra classes get groups named<br/>gitlab-runner-arm64-<class>-asg. With github, set runner\_autoscaler\_options\_arm64 to capacity\_per\_instance = 1<br/>and max\_use\_count = 1: its default max\_use\_count is 10, which reuses VMs. | <pre>object({<br/>    class           = optional(string)<br/>    acquire_timeout = optional(string)<br/>    classes = optional(map(object({<br/>      architecture             = optional(string, "amd64")<br/>      instance_types           = list(string)<br/>      max_instances            = optional(number, 4)<br/>      capacity_per_instance    = optional(number, 1)<br/>      max_use_count            = optional(number, 1)<br/>      ami_id                   = string<br/>      user_data                = optional(string)<br/>      username                 = optional(string, "ubuntu")<br/>      volume_size              = optional(number, 30)<br/>      acquire_timeout          = optional(string)<br/>      subnet_ids               = optional(list(string))<br/>      private_address_only     = optional(bool, true)<br/>      spot_allocation_strategy = optional(string, "price-capacity-optimized")<br/>      policy = optional(list(object({<br/>        periods            = optional(list(string))<br/>        timezone           = optional(string)<br/>        idle_count         = optional(number)<br/>        idle_time          = optional(string)<br/>        scale_factor       = optional(number)<br/>        scale_factor_limit = optional(number)<br/>      })), [])<br/>    })), {})<br/>    github = optional(object({<br/>      repos = list(string)<br/>      token = object({<br/>        name   = string<br/>        arn    = string<br/>        region = string<br/>      })<br/>    }))<br/>    github_runner_version = optional(string, "2.338.2")<br/>    watchdog              = optional(bool, true)<br/>    metrics_listen        = optional(string)<br/>    reclaim = optional(object({<br/>      watch     = optional(bool, true)<br/>      rebalance = optional(bool, false)<br/>    }), {})<br/>  })</pre> | `null` | no |
| <a name="input_runner_instance_amd64"></a> [runner\_instance\_amd64](#input\_runner\_instance\_amd64) | Configuration for the AMD64 GitLab Runner instance. Required when amd64 architecture is specified. subnet\_ids, when set, are the subnets its Auto Scaling group launches into; unset, it uses aws\_subnet\_ids. | <pre>object({<br/>    ami_id                      = string<br/>    additional_tags             = optional(map(string))<br/>    collect_autoscaling_metrics = optional(list(string), null)<br/>    ebs_optimized               = optional(bool, true)<br/>    max_lifetime_seconds        = optional(number, null)<br/>    monitoring                  = optional(bool, false)<br/>    name_prefix                 = optional(string)<br/>    private_address_only        = optional(bool, true)<br/>    block_device_mappings       = optional(map(string), {})<br/>    spot_price                  = optional(string, null)<br/>    spot_allocation_strategy    = optional(string, "price-capacity-optimized")<br/>    ssm_access                  = optional(bool, false)<br/>    type                        = optional(string, "t3.micro")<br/>    instance_type_overrides = optional(list(object({<br/>      instance_type = string<br/>    })), [])<br/>    use_eip              = optional(bool, false)<br/>    iam_instance_profile = optional(string)<br/>    security_group_ids   = optional(list(string), [])<br/>    subnet_ids           = optional(list(string))<br/>    cpu_options = optional(object({<br/>      core_count            = optional(number)<br/>      threads_per_core      = optional(number)<br/>      amd_sev_snp           = optional(string)<br/>      nested_virtualization = optional(string)<br/>    }), null)<br/>  })</pre> | `null` | no |
| <a name="input_runner_instance_arm64"></a> [runner\_instance\_arm64](#input\_runner\_instance\_arm64) | Configuration for the ARM64 GitLab Runner instance. Required when arm64 architecture is specified. subnet\_ids, when set, are the subnets its Auto Scaling group launches into; unset, it uses aws\_subnet\_ids. | <pre>object({<br/>    ami_id                      = string<br/>    additional_tags             = optional(map(string))<br/>    collect_autoscaling_metrics = optional(list(string), null)<br/>    ebs_optimized               = optional(bool, true)<br/>    max_lifetime_seconds        = optional(number, null)<br/>    monitoring                  = optional(bool, false)<br/>    name_prefix                 = optional(string)<br/>    private_address_only        = optional(bool, true)<br/>    block_device_mappings       = optional(map(string), {})<br/>    spot_price                  = optional(string, null)<br/>    spot_allocation_strategy    = optional(string, "price-capacity-optimized")<br/>    ssm_access                  = optional(bool, false)<br/>    type                        = optional(string, "t4g.micro")<br/>    instance_type_overrides = optional(list(object({<br/>      instance_type = string<br/>    })), [])<br/>    use_eip              = optional(bool, false)<br/>    iam_instance_profile = optional(string)<br/>    security_group_ids   = optional(list(string), [])<br/>    subnet_ids           = optional(list(string))<br/>    cpu_options = optional(object({<br/>      core_count            = optional(number)<br/>      threads_per_core      = optional(number)<br/>      amd_sev_snp           = optional(string)<br/>      nested_virtualization = optional(string)<br/>    }), null)<br/>  })</pre> | `null` | no |
| <a name="input_runner_manager"></a> [runner\_manager](#input\_runner\_manager) | For details check https://docs.gitlab.com/runner/configuration/advanced-configuration.html#the-global-section<br/><br/>gitlab\_check\_interval = Number of seconds between checking for available jobs (check\_interval)<br/>maximum\_concurrent\_jobs = The maximum number of jobs which can be processed by all Runners at the same time (concurrent).<br/>prometheus\_listen\_address = Defines an address (<host>:<port>) the Prometheus metrics HTTP server should listen on (listen\_address).<br/>sentry\_dsn = Sentry DSN of the project for the Runner Manager to use (uses legacy DSN format) (sentry\_dsn)<br/>request\_concurrency = Limit of concurrent requests for new jobs from GitLab, set on every [[runners]] entry (request\_concurrency). Omitted from config.toml when null.<br/>feature\_flags = Extra Runner feature flags set on every [[runners]] entry, merged over the module's FF\_USE\_FLEETING\_ACQUIRE\_HEARTBEATS = true. See https://docs.gitlab.com/runner/configuration/feature-flags/<br/>enable\_ssm\_agent = Enable and start amazon-ssm-agent on the Runner Manager from its user data.<br/>ami\_id = The AMI the Runner Manager boots from, an x86\_64 Amazon Linux 2 image. When null, the latest Amazon Linux 2<br/>  AMI at plan time, so a newer one replaces the Manager the next time it is planned.<br/>replacement = How a new Manager takes over from the old one, when the Manager's AMI or user data changes:<br/>  "blue\_green" (default): the new Manager starts first, on the other colour's instance groups, and takes jobs at<br/>    once; the old one stops taking jobs, finishes its running ones, deletes its instances and only then goes. No<br/>    job waits and none is interrupted. Every instance group exists twice, the green one empty when unused.<br/>  "replace": the old Manager goes first and the new one starts after it. The old Manager's running jobs are<br/>    lost, and jobs wait while no Manager runs.<br/>drain\_timeout = Seconds a stopping Manager waits for its running jobs before gitlab-runner is killed (systemd's<br/>  TimeoutStopSec). With blue\_green, also how long the old Manager is kept for its jobs. At most 28800.<br/>launch\_timeout = Seconds a new Manager has to start its runner. A Manager that does not is abandoned and another is tried, and<br/>  during a blue\_green replacement the old one keeps running.<br/>metrics = Ship the Manager's metrics to a Prometheus remote-write endpoint, through a Prometheus in agent mode on<br/>  the Manager: gitlab-runner's own (on prometheus\_listen\_address, or 127.0.0.1:9252 when that is empty) and each<br/>  fleetci runner's (fleetci.metrics\_listen, or a port on 127.0.0.1 from 9483 up).<br/>  remote\_write.url = The endpoint, e.g. an Amazon Managed Service for Prometheus workspace's<br/>    <prometheus\_endpoint>api/v1/remote\_write.<br/>  remote\_write.sigv4\_region = Sign the writes with the Manager's role (SigV4), as Amazon Managed Service for<br/>    Prometheus needs.<br/>  remote\_write.workspace\_arn = An Amazon Managed Service for Prometheus workspace the Manager's role may write to<br/>    (aps:RemoteWrite).<br/>  scrape\_interval = How often each target is scraped (default 30s).<br/>  external\_labels = Labels added to every series, e.g. { environment = "ci" }.<br/>  prometheus\_version = The Prometheus release installed (https://github.com/prometheus/prometheus/releases). | <pre>object({<br/>    gitlab_check_interval     = optional(number, 3)<br/>    maximum_concurrent_jobs   = optional(number, 10)<br/>    prometheus_listen_address = optional(string, "")<br/>    sentry_dsn                = optional(string, "")<br/>    request_concurrency       = optional(number)<br/>    ami_id                    = optional(string)<br/>    feature_flags             = optional(map(bool), {})<br/>    enable_ssm_agent          = optional(bool, false)<br/>    replacement               = optional(string, "blue_green")<br/>    drain_timeout             = optional(number, 7200)<br/>    launch_timeout            = optional(number, 900)<br/>    metrics = optional(object({<br/>      remote_write = object({<br/>        url           = string<br/>        sigv4_region  = optional(string)<br/>        workspace_arn = optional(string)<br/>      })<br/>      scrape_interval    = optional(string, "30s")<br/>      external_labels    = optional(map(string), {})<br/>      prometheus_version = optional(string, "3.15.1")<br/>    }))<br/>  })</pre> | `{}` | no |
| <a name="input_runner_manager_instance_type"></a> [runner\_manager\_instance\_type](#input\_runner\_manager\_instance\_type) | EC2 instance type for the Runner Manager. Must support EBS optimization. | `string` | `"t3.nano"` | no |
| <a name="input_runner_pools"></a> [runner\_pools](#input\_runner\_pools) | Extra runner pools served by the same Runner Manager, keyed by a name that ends up in the pool's launch template,<br/>Auto Scaling group (gitlab-runner-<key>-asg) and runner (runner-<key>). Each pool is one more [[runners]] entry in<br/>config.toml with its own Auto Scaling group, token, executor and options, for a class the per-architecture runners<br/>do not cover (for example a privileged, single-use pool).<br/><br/>architecture = amd64 or arm64; sets the connector's arch.<br/>executor = docker-autoscaler (default) or instance (the job runs directly on the VM).<br/>ami\_id = The AMI the pool's instances boot from.<br/>token = The SSM parameter holding the pool's runner authentication token. Tags and run\_untagged belong to the<br/>  runner's registration in GitLab, not to this module.<br/>on\_invalid\_token = skip (default): a missing or invalid token leaves this pool out of config.toml and the Manager<br/>  starts the other runners; fail: the Manager's boot exits, as it does for the per-architecture runners.<br/>builds\_dir = An absolute [[runners]] builds\_dir. Unset, the runner's own default applies. The instance executor's default is<br/>  relative, and a relative builds directory breaks the runner's cache upload, which resolves its temporary files<br/>  against the project directory; give an instance pool that uses runner\_cache an absolute one.<br/>cache\_dir = An absolute [[runners]] cache\_dir, where the runner keeps a job's cache archive on the instance. The runner<br/>  refuses to use the cache when one of builds\_dir and cache\_dir is absolute and the other relative, as the instance<br/>  executor's default cache\_dir is; set both, or neither.<br/>privileged = With docker-autoscaler, sets [runners.docker] privileged = true; with instance, connects as root unless<br/>  connector.username says otherwise.<br/>instance = Launch settings, as runner\_instance\_amd64 without ami\_id, plus user\_data (plain text, put on the pool's<br/>  launch template) and subnet\_ids (defaults to aws\_subnet\_ids).<br/>autoscaler = As runner\_autoscaler\_options\_amd64. Defaults: capacity\_per\_instance = 1, max\_instances = 2,<br/>  max\_use\_count = 1 for instance (each VM is single-use) and 10 for docker-autoscaler.<br/>policy = As runner\_autoscaler\_policy\_amd64.<br/>docker = [runners.docker] options, as runner\_docker\_options\_amd64; only with docker-autoscaler.<br/>connector = As runner\_autoscaler\_plugin\_connector\_options\_amd64.<br/>plugin = As runner\_autoscaler\_plugin\_options\_amd64; the Auto Scaling group's name is always set by the module.<br/>fleetci = Opt-in per-job VM classes with fleetci (https://github.com/nesty92/fleetci), on a docker-autoscaler pool;<br/>  runner\_fleetci\_amd64 and runner\_fleetci\_arm64 do the same for the main runners.<br/>  The pool stays the same runner, with the same token, tags, docker options and cache; only its<br/>  [runners.autoscaler] changes, from fleeting-plugin-aws to fleeting-plugin-fleetci. The pool's own Auto Scaling<br/>  group, with its autoscaler and policy, becomes the class named by `class`, which is also the default: a job that<br/>  names no class runs where it ran before. GitLab jobs pick a class with `extends: .fleetci-<class>` (fleetci's<br/>  public template, or the fleetci output's ci\_include) and need the tag `fleetci` on this pool's runner; GitHub<br/>  Actions jobs with `runs-on: fleetci-<class>`. Each fleetci pool runs a fleetci of its own, from<br/>  /etc/fleetci/<key>.toml; fleetci\_version says which release.<br/>  class = The name of the pool's own class, such as 2vcpu-4gb. Unset, it is named after the size of the pool's<br/>    instance type, <vCPUs>vcpu-<GiB>gb (c7i.xlarge: 4vcpu-8gb). The pool's ami\_id must then be a fleetci image<br/>    (see classes.ami\_id); fleetci logs in as ubuntu unless connector.username says otherwise.<br/>  acquire\_timeout = How long a job waits for a VM of the pool's class (fleetci's default: 10m).<br/>  classes = More classes, each an Auto Scaling group of its own (gitlab-runner-<key>-<class>-asg), on spot:<br/>    architecture = amd64 (default) or arm64.<br/>    instance\_types = The types the group may launch; more than one makes it a mixed instances policy. Prefer<br/>      non-burstable types (c7a, c7i, m7i, m7g): a T type bills surplus CPU credits for a CPU-bound job.<br/>    max\_instances = The most VMs at once (default 4); a ceiling, nothing runs until a job needs it.<br/>    capacity\_per\_instance, max\_use\_count = Jobs on a VM at once, and before it is removed (both 1: a fresh VM<br/>      per job). More reuses VMs, which github doesn't allow.<br/>    ami\_id = The class's image, built with packer/fleetci/fleetci.pkr.hcl (Ubuntu 24.04 with Docker and<br/>      actions/runner), one per architecture.<br/>    user\_data = Run on each VM's boot, for what the image lacks; none by default.<br/>    username = The SSH user fleetci logs in as (default ubuntu).<br/>    volume\_size = Root volume GiB (default 30).<br/>    acquire\_timeout = How long a job waits for a VM (fleetci's default: 10m).<br/>    policy = Warm VMs by time of day, as runner\_autoscaler\_policy\_amd64. Empty (default): every VM boots for<br/>      its job.<br/>    subnet\_ids = Defaults to aws\_subnet\_ids.<br/>    private\_address\_only = false gives each VM a public IPv4 ($0.005/h), for public subnets without a NAT<br/>      gateway. The Manager still connects privately.<br/>    spot\_allocation\_strategy = As runner\_instance\_amd64's.<br/>  github = GitHub Actions jobs on the same classes: repos as owner/name, and the SSM parameter holding a<br/>    fine-grained token with Actions: Read and Administration: Read and write on them. Every class must then run<br/>    one job per VM: GitHub steps run on the VM itself, so a job could read or change another job's VM. The<br/>    pool's own class reuses VMs unless autoscaler sets capacity\_per\_instance = 1 and max\_use\_count = 1<br/>    (docker-autoscaler's default max\_use\_count is 10). To reuse VMs for GitLab and serve GitHub too, use two<br/>    runners (a pool, or a main runner with runner\_fleetci\_amd64 or runner\_fleetci\_arm64).<br/>  github\_runner\_version = actions/runner release GitHub jobs run: the image's (packer's runner\_version), else it<br/>    is downloaded for each job.<br/>  watchdog = true (default) runs `fleetci watchdog` beside gitlab-runner, which never starts a dead fleeting<br/>    plugin again: if fleetci's plugin dies, the watchdog restarts gitlab-runner after 30 s, which also ends the<br/>    jobs of the Manager's other runners.<br/>  metrics\_listen = Where fleetci serves its Prometheus metrics (/metrics, plain HTTP): how each job fit its class,<br/>    by class (see fleetci's docs/job-usage.md). Unset, nothing is served, unless runner\_manager.metrics is set,<br/>    which gives each fleetci runner a port on 127.0.0.1 from 9483 up and scrapes it.<br/>  reclaim = What fleetci does with a spot VM AWS is taking back. watch (default true) gives no new job to a VM<br/>    with an interruption notice; rebalance (default false) does the same on the earlier rebalance recommendation,<br/>    which is often not followed by an interruption. Running jobs always go on. Applies to all of the runner's<br/>    classes.<br/>  The pool's runner takes as many jobs at once as all its classes hold (max\_instances × capacity\_per\_instance);<br/>  concurrent (runner\_manager.maximum\_concurrent\_jobs) grows by the extra classes' share.<br/><br/>Adding, changing or removing a pool changes the Manager's user data, which replaces the Manager once. The global<br/>concurrent setting (runner\_manager.maximum\_concurrent\_jobs) is shared by every runner. | <pre>map(object({<br/>    architecture = string<br/>    executor     = optional(string, "docker-autoscaler")<br/>    ami_id       = string<br/>    token = object({<br/>      name   = string<br/>      arn    = string<br/>      region = string<br/>    })<br/>    on_invalid_token = optional(string, "skip")<br/>    builds_dir       = optional(string)<br/>    cache_dir        = optional(string)<br/>    privileged       = optional(bool, false)<br/><br/>    instance = optional(object({<br/>      additional_tags             = optional(map(string))<br/>      collect_autoscaling_metrics = optional(list(string), null)<br/>      ebs_optimized               = optional(bool, true)<br/>      max_lifetime_seconds        = optional(number, null)<br/>      monitoring                  = optional(bool, false)<br/>      name_prefix                 = optional(string)<br/>      private_address_only        = optional(bool, true)<br/>      block_device_mappings       = optional(map(string), {})<br/>      spot_price                  = optional(string, null)<br/>      spot_allocation_strategy    = optional(string, "price-capacity-optimized")<br/>      ssm_access                  = optional(bool, false)<br/>      type                        = optional(string, "t3.micro")<br/>      instance_type_overrides = optional(list(object({<br/>        instance_type = string<br/>      })), [])<br/>      use_eip              = optional(bool, false)<br/>      iam_instance_profile = optional(string)<br/>      security_group_ids   = optional(list(string), [])<br/>      cpu_options = optional(object({<br/>        core_count            = optional(number)<br/>        threads_per_core      = optional(number)<br/>        amd_sev_snp           = optional(string)<br/>        nested_virtualization = optional(string)<br/>      }), null)<br/>      user_data  = optional(string)<br/>      subnet_ids = optional(list(string))<br/>    }), {})<br/><br/>    autoscaler = optional(object({<br/>      capacity_per_instance = optional(number)<br/>      max_use_count         = optional(number)<br/>      max_instances         = optional(number)<br/>    }), {})<br/><br/>    policy = optional(list(object({<br/>      periods            = optional(list(string))<br/>      timezone           = optional(string)<br/>      idle_count         = optional(number)<br/>      idle_time          = optional(string)<br/>      scale_factor       = optional(number)<br/>      scale_factor_limit = optional(number)<br/>    })), [{ idle_count = 0, idle_time = "30m" }])<br/><br/>    docker = optional(any)<br/><br/>    connector = optional(object({<br/>      os                     = optional(string, "linux")<br/>      arch                   = optional(string)<br/>      protocol               = optional(string)<br/>      username               = optional(string)<br/>      password               = optional(string)<br/>      key_path               = optional(string)<br/>      use_static_credentials = optional(bool, false)<br/>      keepalive              = optional(string)<br/>      timeout                = optional(string)<br/>      use_external_addr      = optional(bool, false)<br/>    }), {})<br/><br/>    plugin = optional(object({<br/>      profile_name     = optional(string)<br/>      config_file      = optional(string)<br/>      credentials_file = optional(string)<br/>    }), {})<br/><br/>    fleetci = optional(object({<br/>      class           = optional(string)<br/>      acquire_timeout = optional(string)<br/>      classes = optional(map(object({<br/>        architecture             = optional(string, "amd64")<br/>        instance_types           = list(string)<br/>        max_instances            = optional(number, 4)<br/>        capacity_per_instance    = optional(number, 1)<br/>        max_use_count            = optional(number, 1)<br/>        ami_id                   = string<br/>        user_data                = optional(string)<br/>        username                 = optional(string, "ubuntu")<br/>        volume_size              = optional(number, 30)<br/>        acquire_timeout          = optional(string)<br/>        subnet_ids               = optional(list(string))<br/>        private_address_only     = optional(bool, true)<br/>        spot_allocation_strategy = optional(string, "price-capacity-optimized")<br/>        policy = optional(list(object({<br/>          periods            = optional(list(string))<br/>          timezone           = optional(string)<br/>          idle_count         = optional(number)<br/>          idle_time          = optional(string)<br/>          scale_factor       = optional(number)<br/>          scale_factor_limit = optional(number)<br/>        })), [])<br/>      })), {})<br/>      github = optional(object({<br/>        repos = list(string)<br/>        token = object({<br/>          name   = string<br/>          arn    = string<br/>          region = string<br/>        })<br/>      }))<br/>      github_runner_version = optional(string, "2.338.2")<br/>      watchdog              = optional(bool, true)<br/>      metrics_listen        = optional(string)<br/>      reclaim = optional(object({<br/>        watch     = optional(bool, true)<br/>        rebalance = optional(bool, false)<br/>      }), {})<br/>    }))<br/>  }))</pre> | `{}` | no |
| <a name="input_runner_ssm_token_amd64"></a> [runner\_ssm\_token\_amd64](#input\_runner\_ssm\_token\_amd64) | The SSM parameter that stores the authentication token for the Runner (amd64). Required when amd64 architecture is specified. | <pre>object({<br/>    name   = string<br/>    arn    = string<br/>    region = string<br/>  })</pre> | `null` | no |
| <a name="input_runner_ssm_token_arm64"></a> [runner\_ssm\_token\_arm64](#input\_runner\_ssm\_token\_arm64) | The SSM parameter that stores the authentication token for the Runner (arm64). Required when arm64 architecture is specified. | <pre>object({<br/>    name   = string<br/>    arn    = string<br/>    region = string<br/>  })</pre> | `null` | no |
| <a name="input_suppressed_tags"></a> [suppressed\_tags](#input\_suppressed\_tags) | List of tag keys which are automatically removed and never added as default tag by the module. | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | A map of tags to apply to all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_auto_scaling_group_ids"></a> [auto\_scaling\_group\_ids](#output\_auto\_scaling\_group\_ids) | n/a |
| <a name="output_fleetci"></a> [fleetci](#output\_fleetci) | Per runner with fleetci (amd64, arm64 or a pool's key): its runner name, default class, each class's Auto Scaling group and GitHub label, and ci\_include, a GitLab CI include to commit as .gitlab/fleetci.yml (jobs pick a class with extends: .fleetci-<class>; fleetci's public template does the same for its standard classes). Null when no runner has fleetci. |
| <a name="output_launch_template_ids"></a> [launch\_template\_ids](#output\_launch\_template\_ids) | n/a |
| <a name="output_pools"></a> [pools](#output\_pools) | Every runner pool, the per-architecture ones included, keyed as in config.toml: its Auto Scaling group (blue), its green one (null with replacement = "replace"), launch template and runner name. |
| <a name="output_runner_manager_asg_name"></a> [runner\_manager\_asg\_name](#output\_runner\_manager\_asg\_name) | The Runner Manager's Auto Scaling group. Replace the Manager by hand with an instance refresh of it. |
| <a name="output_runner_manager_role_name"></a> [runner\_manager\_role\_name](#output\_runner\_manager\_role\_name) | The Runner Manager's IAM role, for a consumer that must attach a policy of its own. |
| <a name="output_runner_manager_security_group_id"></a> [runner\_manager\_security\_group\_id](#output\_runner\_manager\_security\_group\_id) | The Runner Manager's security group. |
| <a name="output_runner_security_group_id"></a> [runner\_security\_group\_id](#output\_runner\_security\_group\_id) | The security group every runner instance carries, which admits SSH and WinRM from the Runner Manager. |
<!-- END_TF_DOCS -->