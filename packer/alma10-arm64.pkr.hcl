packer {
  required_plugins {
    amazon  = { source = "github.com/hashicorp/amazon", version = ">= 1.3.0" }
    ansible = { source = "github.com/hashicorp/ansible", version = ">= 1.1.0" }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "instance_type" {
  type    = string
  default = "t4g.medium"
}

variable "root_volume_size" {
  type    = number
  default = 20
}

# Subnet for the build instance. Empty = default VPC. Must give the instance a public IP
# (or be reachable from wherever Packer runs, e.g. the GitHub runner).
variable "subnet_id" {
  type    = string
  default = ""
}

# Customer-managed KMS key (ARN) for the root volume. Empty = aws/ebs default key.
# REQUIRED if you share the AMI: AMIs encrypted with aws/ebs cannot be shared.
variable "kms_key_id" {
  type    = string
  default = ""
}

# AWS account IDs allowed to launch the AMI, e.g. ["111122223333"].
variable "ami_users" {
  type    = list(string)
  default = []
}

# AWS Organization ARNs, e.g. ["arn:aws:organizations::111122223333:organization/o-abc123"].
variable "ami_org_arns" {
  type    = list(string)
  default = []
}

# Organizational unit ARNs, e.g. ["arn:aws:organizations::111122223333:ou/o-abc123/ou-ab12-cdef3456"].
variable "ami_ou_arns" {
  type    = list(string)
  default = []
}

locals {
  timestamp = formatdate("YYYYMMDD-hhmm", timestamp())
  repo_root = "${path.root}/.."
}

source "amazon-ebs" "alma" {
  region          = var.region
  instance_type   = var.instance_type
  subnet_id       = var.subnet_id
  ssh_username    = "ec2-user"
  ami_name        = "golden-alma10-arm64-${local.timestamp}"
  ami_description = "Hardened AlmaLinux 10 (arm64) golden image with nginx"

  # Resulting AMI requires IMDSv2.
  imds_support = "v2.0"

  # Launch permissions. Target accounts can launch/copy the AMI; snapshots stay private.
  ami_users    = var.ami_users
  ami_org_arns = var.ami_org_arns
  ami_ou_arns  = var.ami_ou_arns

  # Build instance also requires IMDSv2.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  # Only allow SSH to the build instance from this machine's public IP,
  # instead of Packer's default of 0.0.0.0/0.
  temporary_security_group_source_public_ip = true
  temporary_key_pair_type                   = "ed25519"
  ssh_timeout                               = "10m"

  source_ami_filter {
    filters = {
      name                = "AlmaLinux OS 10*"
      architecture        = "arm64"
      virtualization-type = "hvm"
      root-device-type    = "ebs"
    }
    owners      = ["764336703387"] # AlmaLinux official AMI owner ID
    most_recent = true
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1" # confirm with RootDeviceName from describe-images
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    encrypted             = true
    kms_key_id            = var.kms_key_id
    delete_on_termination = true
  }

  tags = {
    Name      = "golden-alma10-arm64"
    Project   = "golden-ami"
    Arch      = "arm64"
    SourceAMI = "{{ .SourceAMI }}"
    BuildTime = local.timestamp
  }
  snapshot_tags = {
    Name    = "golden-alma10-arm64"
    Project = "golden-ami"
  }
  run_tags = {
    Name    = "packer-golden-alma10-arm64"
    Project = "golden-ami"
  }
}

build {
  sources = ["source.amazon-ebs.alma"]

  provisioner "shell" {
    inline = ["sudo dnf -y update"]
  }

  provisioner "shell" {
    script = "${local.repo_root}/scripts/install-ssm-agent.sh"
  }

  # stage 2: OS hardening + nginx
  provisioner "ansible" {
    playbook_file    = "${local.repo_root}/ansible/harden.yml"
    user             = "ec2-user"
    use_proxy        = false
    extra_arguments  = ["--extra-vars", "ansible_python_interpreter=/usr/bin/python3"]
    ansible_env_vars = ["ANSIBLE_HOST_KEY_CHECKING=False", "ANSIBLE_NOCOLOR=True"]
  }

  # Fail the build if the image isn't in the expected state.
  provisioner "shell" {
    script = "${local.repo_root}/scripts/validate.sh"
  }

  provisioner "shell" {
    script = "${local.repo_root}/scripts/cleanup.sh"
  }

  post-processor "manifest" {
    output     = "${local.repo_root}/manifest.json"
    strip_path = true
  }
}
