# Changelog

## [5.0.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/4.1.0...5.0.0) (2026-12-23)


### ⚠ BREAKING CHANGES

* aws_instance.runner_manager becomes an Auto Scaling group with a launch template, which replaces the Manager once on upgrade. The runner_manager_id output is removed in favor of runner_manager_asg_name. With blue_green, every instance group gets a green twin. The AWS provider must be 5.32 or later.

### Features

* replace the Runner Manager without interrupting or holding jobs ([#71](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/71)) ([ea6c955](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/ea6c955f4beb0c57075429995bfeeb2847059220))


### Bug Fixes

* gzip the Manager's user data, which outgrows EC2's 16 KB limit ([#70](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/70)) ([ed2bcc6](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/ed2bcc6d2078b294a7662cbe72140e5b4d83bc41))

## [4.1.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/4.0.0...4.1.0) (2026-11-20)


### Features

* runner_manager.ami_id pins the Manager's AMI ([570ba28](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/570ba2839627191eddb14108d7a4dfb94f44b328))


### Bug Fixes

* allow the ecr-login credential helper ecr_job_images names ([570ba28](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/570ba2839627191eddb14108d7a4dfb94f44b328))

## [4.0.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.10.0...4.0.0) (2026-11-19)


### ⚠ BREAKING CHANGES

* the fleetci_usage_history variable is gone, with its S3 restore at boot, the fleetci-usage-sync timer and service, and the Manager's S3 policy for it. Remove the variable from your configuration; back up /var/lib/fleetci/<runner>/usage.jsonl yourself to keep it.

### Features

* drop fleetci_usage_history ([#66](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/66)) ([f7020ed](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f7020ed11251b39832dcc8af117ff34de05ea2f5))

## [3.10.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.9.3...3.10.0) (2026-11-16)


### Features

* fleetci 0.8.0 with job sizing, metrics and Spot reclaim settings ([#62](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/62)) ([b706889](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/b7068890e3f9fc0e010fad103c876ef1d8312036))

## [3.9.3](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.9.2...3.9.3) (2026-11-06)


### Bug Fixes

* **packer:** the local disk unit no longer breaks the VM's boot order ([#59](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/59)) ([bd2282d](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/bd2282dcdedf27c0d7a2e1e9f2bc31ae50e40ced))

## [3.9.2](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.9.1...3.9.2) (2026-11-06)


### Bug Fixes

* **packer:** fleetci VMs put Docker and the job cache on local NVMe ([#57](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/57)) ([cf63ba9](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/cf63ba9a0f10d75aa980bc8e25805b9285c55dd1))

## [3.9.1](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.9.0...3.9.1) (2026-11-06)


### Bug Fixes

* the main runners keep the job's fleetci class in config.toml ([#55](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/55)) ([817e959](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/817e959b958236cb00b2e58064665d76551641fa))

## [3.9.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.8.0...3.9.0) (2026-11-05)


### Features

* fleetci on a runner pool instead of a runner of its own ([#53](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/53)) ([1be4254](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/1be425471a081bc3796bd43a40d27137c1731930))
* fleetci on the main runners ([f057016](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f0570161c1d517d55cf950c74e6fe359e2019840))
* opt-in per-job VM classes with fleetci ([#51](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/51)) ([ed0eded](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/ed0eded69ab030911fb8ac51653fd55d3d8e845c))


### Bug Fixes

* keep the documented autoscaler defaults when only some are set ([f057016](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f0570161c1d517d55cf950c74e6fe359e2019840))

## [3.8.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.7.0...3.8.0) (2026-11-04)


### Features

* let a runner pool set an absolute cache_dir beside its builds_dir ([#48](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/48)) ([7df8e0c](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/7df8e0cb6d14663ca7b01c2b2892f8013600bbe5))

## [3.7.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.6.0...3.7.0) (2026-11-03)


### Features

* let a runner pool set an absolute builds_dir, and the Manager list the cache bucket ([#46](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/46)) ([2f59b99](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/2f59b99a43639094d809240def5599292a667551))

## [3.6.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.5.0...3.6.0) (2026-11-03)


### Features

* let each architecture's runners launch into their own subnets ([#44](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/44)) ([eb27231](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/eb272314a76343d993d039bd609473199d8cf652))

## [3.5.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.4.0...3.5.0) (2026-11-02)


### Features

* let every runner share one job cache in S3 ([#42](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/42)) ([7578263](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/75782631b69c65256d72d844745c11edb8fa72a6))

## [3.4.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.3.0...3.4.0) (2026-10-29)


### Features

* let a consumer set variables on every job the runners take ([#38](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/38)) ([a13d529](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/a13d5294520ba4fa36c1c1b765aff1adbe80b05b))

## [3.3.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.2.0...3.3.0) (2026-10-29)


### Features

* let jobs pull their images from this account's ECR with no login in CI ([#36](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/36)) ([4d0c707](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/4d0c707794efbd9fcd686a4a23bf45df96410533))

## [3.2.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.1.0...3.2.0) (2026-10-20)


### Features

* let a runner group choose its spot allocation strategy ([#34](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/34)) ([f2095ca](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f2095ca0b31500e5baefe0043b92af4f0c942721))

## [3.1.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.0.1...3.1.0) (2026-10-19)


### Features

* add runner_pools for caller-defined runner classes on the same manager ([#32](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/32)) ([89a5b2d](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/89a5b2dff459ce1b32a2f61e18b7436cf83bb9d9))

## [3.0.1](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/3.0.0...3.0.1) (2026-10-11)


### Bug Fixes

* pass the runner manager's user data as plain text ([#30](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/30)) ([0b83a68](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/0b83a6825a76ccf89a46fba2e426660751cdb865))

## [3.0.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/2.0.0...3.0.0) (2026-10-11)


### ⚠ BREAKING CHANGES

* security group rules are standalone resources, and removing the inline blocks does not remove the rules from AWS. Before applying on an existing deployment, import the rules it already has, or the apply fails with InvalidPermission.Duplicate. Rules the module no longer declares stay in place, unmanaged, until revoked by hand. See the README's "Upgrading from 2.0.x".

### Features

* launch runners across instance_type_overrides through a mixed instances policy ([6768c03](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/6768c03392b79ed99a6ad879f8741b40aa60ebe5))

## [2.0.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.6.0...2.0.0) (2026-05-16)


### ⚠ BREAKING CHANGES

* minimum supported Terraform is now 1.9. Consumers on Terraform 1.3-1.8 or OpenTofu 1.6-1.8 will need to upgrade.

### Continuous Integration

* add validation and security workflows with module hardening ([#19](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/19)) ([5240924](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/5240924f5ec7a0f1aea7ba3d0e224400e150afc8))

## [1.6.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.5.0...1.6.0) (2026-05-12)


### Features

* add support for cpu_options and ssm ([#17](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/issues/17)) ([be77bb7](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/be77bb7f44d3713ebd2bec3381ade7176b5653e9))

## [1.5.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.4.1...1.5.0) (2025-11-12)


### Features

* add feature flag for heartbeats ([5348490](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/534849071c2c112d30a6fd62bcb3ec5f24d01d16))
* Add release-please configuration and release workflow ([ced2c38](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/ced2c386b6cc08469f07b12fcf8cd804187c1a55))
* Add Terraform configuration files and Packer configuration ([d7b3edc](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/d7b3edc5462da54046517d91589f2f566733b5d1))
* Add variables for AMD64 and ARM64 AMI IDs for GitLab Runner instances ([8211ce4](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/8211ce4f8deaabe92ed3707374c5305d60617ce9))
* Enhance multi-architecture support for GitLab Runner configuration ([010f474](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/010f474756f30667503ec5d76d55a49ff4baa7bb))


### Bug Fixes

* add DescribeSpotInstanceRequests permission ([c7bf8cd](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/c7bf8cdb18b601706311b0b95f94254afd8f6638))
* Add example README ([6ac7073](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/6ac7073f1c63da5896b7d7dbfbf523923efac0de))
* Remove unused variables for GitLab Runner registration tokens ([0abcc8d](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/0abcc8daa1c70dc45f92de17565b6c72ed855ae2))
* Suspend AZRebalance in ASG to prevent spot rescheduling ([a19ad01](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/a19ad01bbf3bbeab779b8480cc61eef43979dded))
* Update architecture diagram URL ([f478aa0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f478aa0a77d6cc787f5178870aceac89a2fa1677))
* Update RELEASE_PLEASE_TOKEN in release workflow ([86629e7](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/86629e725bfde51e5adfbb8c3af321a9057bba75))
* Update release-please configuration file ([c852e6f](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/c852e6f01a630e2e7e9ce281a088c6bd4a7cb831))
* Use private address only by default on Amd64 instances ([39ba0e0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/39ba0e034462cf1bd9bfbc85dbb883b27bdc0e6a))

## [1.4.1](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.4.0...1.4.1) (2025-07-23)


### Bug Fixes

* Suspend AZRebalance in ASG to prevent spot rescheduling ([a19ad01](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/a19ad01bbf3bbeab779b8480cc61eef43979dded))

## [1.4.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.3.0...1.4.0) (2025-07-16)


### Features

* add feature flag for heartbeats ([5348490](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/534849071c2c112d30a6fd62bcb3ec5f24d01d16))

## [1.3.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.2.0...1.3.0) (2025-02-18)


### Features

* Enhance multi-architecture support for GitLab Runner configuration ([010f474](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/010f474756f30667503ec5d76d55a49ff4baa7bb))

## [1.2.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.1.4...1.2.0) (2024-05-28)


### Features

* Add variables for AMD64 and ARM64 AMI IDs for GitLab Runner instances ([8211ce4](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/8211ce4f8deaabe92ed3707374c5305d60617ce9))

## [1.1.4](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.1.3...1.1.4) (2024-04-04)


### Bug Fixes

* Use private address only by default on Amd64 instances ([39ba0e0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/39ba0e034462cf1bd9bfbc85dbb883b27bdc0e6a))

## [1.1.3](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.1.2...1.1.3) (2024-04-03)


### Bug Fixes

* Update architecture diagram URL ([f478aa0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/f478aa0a77d6cc787f5178870aceac89a2fa1677))

## [1.1.2](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.1.1...1.1.2) (2024-04-03)


### Bug Fixes

* Remove unused variables for GitLab Runner registration tokens ([0abcc8d](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/0abcc8daa1c70dc45f92de17565b6c72ed855ae2))

## [1.1.1](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/1.1.0...1.1.1) (2024-04-03)


### Bug Fixes

* Add example README ([6ac7073](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/6ac7073f1c63da5896b7d7dbfbf523923efac0de))
* Update RELEASE_PLEASE_TOKEN in release workflow ([86629e7](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/86629e725bfde51e5adfbb8c3af321a9057bba75))

## [1.1.0](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/compare/v1.0.0...1.1.0) (2024-04-03)


### Features

* Add release-please configuration and release workflow ([ced2c38](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/ced2c386b6cc08469f07b12fcf8cd804187c1a55))
* Add Terraform configuration files and Packer configuration ([d7b3edc](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/d7b3edc5462da54046517d91589f2f566733b5d1))


### Bug Fixes

* Update release-please configuration file ([c852e6f](https://github.com/nesty92/terraform-aws-gitlab-runner-autoscaler/commit/c852e6f01a630e2e7e9ce281a088c6bd4a7cb831))
