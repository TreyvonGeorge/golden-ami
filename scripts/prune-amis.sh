#!/usr/bin/env bash
# CI helper (runs on the GitHub runner, not in the image).
# Keep the newest N golden AMIs; deregister older ones and delete their snapshots.
# Usage: prune-amis.sh <keep> [ami-id-to-never-delete]
# AMI_NAME_TAG selects which arch to prune (golden-alma10-arm64 or golden-alma10-x86_64).
# Set DRY_RUN=1 to only print what would be deleted.
set -euo pipefail

keep="${1:-3}"
protect="${2:-}"
name_tag="${AMI_NAME_TAG:-golden-alma10-arm64}"

[[ "$keep" =~ ^[1-9][0-9]*$ ]] || { echo "keep must be a number >= 1, got '$keep'" >&2; exit 1; }

# Newest first, skip the first $keep.
old="$(aws ec2 describe-images --owners self \
  --filters "Name=tag:Project,Values=golden-ami" "Name=tag:Name,Values=${name_tag}" "Name=state,Values=available" \
  --query "reverse(sort_by(Images,&CreationDate))[${keep}:].ImageId" --output text)"

if [[ -z "$old" || "$old" == "None" ]]; then
  echo "Nothing to prune (keeping newest ${keep})."
  exit 0
fi

for ami in $old; do
  if [[ "$ami" == "$protect" ]]; then
    echo "Skipping ${ami} (just built)"
    continue
  fi
  snaps="$(aws ec2 describe-images --image-ids "$ami" \
    --query 'Images[0].BlockDeviceMappings[].Ebs.SnapshotId' --output text)"
  echo "Pruning ${ami} (snapshots: ${snaps})"
  [[ "${DRY_RUN:-0}" == "1" ]] && continue

  aws ec2 deregister-image --image-id "$ami"
  for snap in $snaps; do
    [[ "$snap" == snap-* ]] || continue
    aws ec2 delete-snapshot --snapshot-id "$snap" \
      || echo "WARN: could not delete ${snap} (in use elsewhere?); leaving it" >&2
  done
done
