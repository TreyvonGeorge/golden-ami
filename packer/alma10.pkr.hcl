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

# Build instance type per architecture.
variable "instance_types" {
  type = map(string)
  default = {
    arm64  = "t4g.medium"
    x86_64 = "t3.medium"
  }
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

# Shared settings for every architecture. Arch-specific fields (instance type, source AMI,
# names, tags) are set per build below; Packer does not allow setting a field in both places.

source "amazon-ebs" "alma" {
  region       = var.region
  subnet_id    = var.subnet_id
  ssh_username = "ec2-user"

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

  launch_block_device_mappings {
    device_name           = "/dev/sda1" # confirm with RootDeviceName from describe-images
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    encrypted             = true
    kms_key_id            = var.kms_key_id
    delete_on_termination = true
  }
}

build {
  # Build one arch with: packer build -only='amazon-ebs.arm64' packer/   (or amazon-ebs.x86_64)
  dynamic "source" {
    for_each = ["arm64", "x86_64"]
    labels   = ["amazon-ebs.alma"]
    content {
      name            = source.value
      instance_type   = var.instance_types[source.value]
      ami_name        = "golden-alma10-${source.value}-${local.timestamp}"
      ami_description = "Hardened AlmaLinux 10 (${source.value}) golden image with nginx"

      source_ami_filter {
        filters = {
          name                = "AlmaLinux OS 10*"
          architecture        = source.value
          virtualization-type = "hvm"
          root-device-type    = "ebs"
        }
        owners      = ["764336703387"] # AlmaLinux official AMI owner ID
        most_recent = true
      }

      tags = {
        Name      = "golden-alma10-${source.value}"
        Project   = "golden-ami"
        Arch      = source.value
        SourceAMI = "{{ .SourceAMI }}"
        BuildTime = local.timestamp
      }
      snapshot_tags = {
        Name    = "golden-alma10-${source.value}"
        Project = "golden-ami"
      }
      run_tags = {
        Name    = "packer-golden-alma10-${source.value}"
        Project = "golden-ami"
      }
    }
  }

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
    output      = "${local.repo_root}/manifest.json"
    strip_path  = true
    custom_data = { arch = source.name }
  }
}
