#!/usr/bin/env bash
set -euo pipefail

if ! rpm -q amazon-ssm-agent >/dev/null 2>&1; then
  case "$(uname -m)" in
    aarch64) arch=linux_arm64 ;;
    x86_64)  arch=linux_amd64 ;;
    *) echo "unsupported arch" >&2; exit 1 ;;
  esac
  token="$(curl -fsS --retry 3 -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')"
  region="$(curl -fsS --retry 3 -H "X-aws-ec2-metadata-token: ${token}" \
    http://169.254.169.254/latest/meta-data/placement/region)"
  if [[ -z "${region}" ]]; then
    echo "could not determine region from IMDS" >&2
    exit 1
  fi
  sudo dnf -y install "https://s3.${region}.amazonaws.com/amazon-ssm-${region}/latest/${arch}/amazon-ssm-agent.rpm"
fi

sudo systemctl enable amazon-ssm-agent
