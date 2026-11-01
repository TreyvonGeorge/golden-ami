packer {
  required_plugins {
    amazon  = { source = "github.com/hashicorp/amazon",  version = ">= 1.3.0" }
    ansible = { source = "github.com/hashicorp/ansible", version = ">= 1.1.0" }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

source "amazon-ebs" "alma" {
  region        = var.region
  instance_type = "t4g.medium"
  ssh_username  = "ec2-user"
  ami_name      = "golden-alma10-arm64-${formatdate("YYYYMMDD-hhmm", timestamp())}"
  imds_support  = "v2.0"

  source_ami_filter {
    filters     = { name = "AlmaLinux OS 10*", architecture = "arm64" }
    owners      = ["764336703387"]
    most_recent = true
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1"   # confirm with RootDeviceName from describe-images
    volume_size           = 20
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  tags = { Name = "golden-alma10-arm64", Project = "golden-ami", Arch = "arm64" }
}

build {
  sources = ["source.amazon-ebs.alma"]

  provisioner "shell" {
    inline = ["sudo dnf -y update"]
  }

  provisioner "shell" {
    script = "scripts/install-ssm-agent.sh"
  }

  # stage 2:
  # provisioner "ansible" { playbook_file = "ansible/harden.yml" }

  provisioner "shell" {
    script = "scripts/cleanup.sh"
  }
}