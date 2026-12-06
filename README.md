# golden-ami

Hardened AlmaLinux 10 AMIs (arm64 and x86_64) for running nginx on AWS, built with Packer and Ansible.

## Build

Prereqs: Packer, Ansible (`brew install packer ansible`), AWS credentials for the target account.

```sh
packer init packer/
packer validate packer/
packer build packer/                       # builds both arm64 and x86_64 in parallel
packer build -only='amazon-ebs.x86_64' packer/   # just one arch (or amazon-ebs.arm64)
```

`-var region=us-west-2` changes the region. Build instance types are set by the `instance_types` map
(defaults `t4g.medium` / `t3.medium`). AMI IDs are written to `manifest.json`, with `custom_data.arch` on each entry.

## Pipeline

1. `dnf update`
2. `scripts/install-ssm-agent.sh`: SSM agent, for shell access without opening port 22
3. `ansible/harden.yml`: OS hardening plus nginx
4. `scripts/validate.sh`: fails the build if SELinux, sshd, nginx, firewall or services aren't as expected
5. `scripts/cleanup.sh`: removes keys, machine-id, logs and cloud-init state

## What's in the image

| Area | Setting |
|---|---|
| Access | IMDSv2 required; SSH key-only, no root, no forwarding; SSM agent enabled |
| MAC | SELinux enforcing (the build fails otherwise) |
| Firewall | firewalld: ssh, http, https only |
| Kernel | sysctl network/kernel hardening; unused fs/protocol modules disabled; no core dumps |
| Audit | auditd rules for identity, sudoers, sshd, SELinux, time, modules, `/etc/nginx`; on x86_64 the syscall rules also cover 32-bit (b32) calls |
| Time | chrony prefers Amazon Time Sync (169.254.169.123) |
| Patching | `dnf-automatic` applies **security** errata daily (`auto_security_updates` in the playbook) |
| Disk | Encrypted gp3 root volume |
| nginx | `server_tokens off`, request limits and timeouts, TLS 1.2/1.3 using the system crypto policy, security headers, systemd sandboxing, `LimitNOFILE=65535` |

## Using nginx

* The default server listens on `:80` and serves `/healthz`. Use that as the ALB target-group health check path.
* Put your sites in `/etc/nginx/conf.d/*.conf`. Snippets:
  * `include /etc/nginx/snippets/security-headers.conf;`
  * `include /etc/nginx/snippets/tls.conf;` (adds HSTS) when terminating TLS on the instance
* **Reverse proxy to a local app:** SELinux blocks nginx from making outbound connections by default. Enable it with
  `setsebool -P httpd_can_network_connect 1`. For a non-standard listen port, run
  `semanage port -a -t http_port_t -p tcp <port>` and `firewall-cmd --permanent --add-port=<port>/tcp && firewall-cmd --reload`.
* **Serving content from a custom directory:** label it with `semanage fcontext -a -t httpd_sys_content_t '/srv/www(/.*)?' && restorecon -R /srv/www`.
* **Behind an ALB:** keepalive is set to 75s, longer than the ALB's 60s idle timeout. To log client IPs, add
  `set_real_ip_from <vpc-cidr>; real_ip_header X-Forwarded-For;`.

## Notes

* `AllowTcpForwarding no` and `ip_forward = 0` will break SSH tunnels and containers. Relax them in
  `ansible/files/` if you need either.
* If you rely on SSM only, you can remove `ssh` from `firewall_services` and drop port 22 from your security groups.

## CI: building from GitHub Actions

`.github/workflows/packer.yml`:

* **Pull requests:** `packer fmt`/`validate`, ansible syntax check and shellcheck. No AWS access.
* **Push to `main` / manual run / every Monday 06:00 UTC:** builds both AMIs in your account, as a matrix job per arch
  (each arch publishes and prunes independently; one failing doesn't cancel the other). Auth uses GitHub OIDC, so no AWS keys are stored in GitHub.
  After a successful build, the workflow:
  1. Writes the AMI ID to SSM parameter **`/golden-ami/alma10-arm64/latest`** or **`/golden-ami/alma10-x86_64/latest`**.
  2. Keeps the newest `KEEP_AMIS` AMIs per arch (default 3) and deregisters older ones and deletes their snapshots (`scripts/prune-amis.sh`).

### Always launching the newest AMI

Point launch templates at the SSM parameter instead of a fixed AMI ID:

```sh
aws ec2 create-launch-template --launch-template-name web \
  --launch-template-data '{"ImageId":"resolve:ssm:/golden-ami/alma10-arm64/latest","InstanceType":"t4g.small"}'
```

For Intel/AMD instance types (t3, m7i, c7a, ...) use `/golden-ami/alma10-x86_64/latest`. The AMI's architecture must match the instance type.

New instances then use the newest AMI. Existing instances keep running their old one until replaced: for an Auto Scaling group, run
`aws autoscaling start-instance-refresh --auto-scaling-group-name <asg>`.
Don't hard-code AMI IDs anywhere: pruning deregisters old AMIs, and launches that reference them will fail.

### One-time AWS setup (run with admin credentials, in the account that will own the AMI)

The files in `iam/` are templates. Fill in your values first (writes to `build/iam/`, which is git-ignored):

```sh
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
GITHUB_OWNER=<your-github-user-or-org>
# GitHub's OIDC subject uses immutable numeric IDs: repo:<owner>@<owner_id>/<repo>@<repo_id>:...
read -r OWNER_ID REPO_ID < <(gh api "repos/$GITHUB_OWNER/golden-ami" --jq '"\(.owner.id) \(.id)"')

mkdir -p build/iam
for f in iam/*.json; do
  sed -e "s/ACCOUNT_ID/$ACCOUNT_ID/g" -e "s/GITHUB_OWNER/$GITHUB_OWNER/g" \
      -e "s/OWNER_ID/$OWNER_ID/g" -e "s/REPO_ID/$REPO_ID/g" "$f" > "build/$f"
done
```

Then, with admin credentials in the account that will own the AMI:

```sh

# 1. Trust GitHub's OIDC issuer (once per account)
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com

# 2. Role that only this repo's `aws` environment can assume
aws iam create-role --role-name golden-ami-packer \
  --assume-role-policy-document file://build/iam/github-oidc-trust.json

# 3. Packer permissions
aws iam put-role-policy --role-name golden-ami-packer \
  --policy-name packer-build --policy-document file://build/iam/packer-build-policy.json
```

### GitHub setup

```sh
gh secret set AWS_ROLE_ARN --body "arn:aws:iam::$ACCOUNT_ID:role/golden-ami-packer"
gh variable set AWS_REGION --body "us-east-1"
```

Under **Settings → Environments → `aws`**, limit deployment branches to `main` and optionally add required reviewers.
The role trust policy only accepts tokens from that environment. If the repo is public, also set
**Settings → Actions → General → Fork pull request workflows** to require approval for outside contributors.

Values that identify your AWS account are **secrets**, so they're masked in Actions logs (which are public on a public repo).
Non-identifying settings are plain variables.

| Name | Kind | Purpose |
|---|---|---|
| `AWS_ROLE_ARN` | secret | Role assumed through OIDC (required) |
| `PACKER_SUBNET_ID` | secret | Build subnet if the account has no default VPC. It must assign public IPs. |
| `AMI_KMS_KEY_ID` | secret | Customer-managed KMS key ARN (required for sharing) |
| `AMI_SHARE_ACCOUNTS` | secret | JSON list of account IDs, e.g. `["111122223333"]` |
| `AMI_SHARE_ORG_ARNS` / `AMI_SHARE_OU_ARNS` | secret | JSON list of Organization / OU ARNs |
| `AWS_REGION` | variable | Build region (default `us-east-1`) |
| `KEEP_AMIS` | variable | How many recent AMIs to keep per arch (default `3`) |

## Sharing the AMI with other AWS accounts

The root volume is encrypted, and **AMIs encrypted with the default `aws/ebs` key cannot be shared**.
To share, use a customer-managed key:

```sh
# Replace SHARE_WITH_ACCOUNT in build/iam/kms-key-policy.json first
aws kms create-key --description "golden-ami EBS" --policy file://build/iam/kms-key-policy.json
aws kms create-alias --alias-name alias/golden-ami --target-key-id <KeyId>
gh secret set AMI_KMS_KEY_ID     --body "arn:aws:kms:us-east-1:$ACCOUNT_ID:key/<KeyId>"
gh secret set AMI_SHARE_ACCOUNTS --body '["111122223333"]'
```

Locally, the same settings are Packer variables, e.g. `packer build -var 'ami_users=["111122223333"]' -var kms_key_id=arn:... packer/`.

Consuming accounts:
* The shared AMI appears under **AMIs → Private images** (or `aws ec2 describe-images --executable-users self`).
* To launch it, the launching principal (user, role, or ASG service-linked role) needs `kms:CreateGrant`/`Decrypt`/`DescribeKey` on your key in its own IAM policy.
  The key policy alone is not enough.
* For stability, they can `aws ec2 copy-image` it into their own account and re-encrypt it with their own key.
* The AMI is regional. To use it in other regions, add `ami_regions` and `region_kms_key_ids` to the Packer source.
