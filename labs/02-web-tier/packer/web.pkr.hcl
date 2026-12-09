# Lab 2 golden image: Amazon Linux 2023 (Arm) + OS updates + the Phase 2
# Ansible playbook, verified under real systemd, saved as an AMI.
#
# Access to the build server (decision 3A): SSH tunnelled through Session
# Manager. With ssh_interface = "session_manager" and an instance profile,
# Packer's temporary security group gets NO inbound rule (plugin v1.8.4 source,
# builder/ebs/builder.go: SkipSSHRuleCreation = SSMAgentEnabled()).

locals {
  build_id    = formatdate("YYYYMMDD-hhmmss", timestamp())
  app_version = var.app_version != "" ? var.app_version : local.build_id

  # The broken image (Phase 5 rollback drill) gets a different name, so the web
  # tier's default image lookup (olaolu-web-*) can never pick it by accident.
  image_name = var.health_fault ? "olaolu-broken-web-${local.build_id}" : "olaolu-web-${local.build_id}"

  common_tags = {
    Project     = "olaolu-aws-project"
    Environment = "dev"
    Owner       = "Olaolu-Ohiomoba"
    ManagedBy   = "packer"
    Lab         = "02-web-tier"
  }
}

# The source image: always the latest Amazon Linux 2023 Arm release,
# read from AWS's public parameter (so the build starts fully patched).
data "amazon-parameterstore" "al2023_arm64" {
  name   = var.source_ami_parameter
  region = var.region
}

source "amazon-ebs" "web" {
  region        = var.region
  instance_type = var.instance_type
  source_ami    = data.amazon-parameterstore.al2023_arm64.value

  # Network: a Lab 1 dev public subnet, found by its Name tag.
  # The temporary public IP is only for OS updates and reaching Systems Manager
  # (no NAT gateway); it disappears with the build server.
  subnet_filter {
    filters = {
      "tag:Name" = var.build_subnet_name
    }
  }
  associate_public_ip_address = true

  # Access: SSH inside a Session Manager tunnel, no inbound port (3A).
  communicator            = "ssh"
  ssh_username            = "ec2-user"
  ssh_interface           = "session_manager"
  temporary_key_pair_type = "ed25519"

  # Temporary instance profile: only what the SSM Agent needs to open the
  # tunnel. Packer creates it for the build and deletes it afterwards.
  temporary_iam_instance_profile_policy_document {
    Version = "2012-10-17"
    Statement {
      Effect = "Allow"
      Action = [
        "ssm:UpdateInstanceInformation",
        "ssmmessages:CreateControlChannel",
        "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel",
        "ssmmessages:OpenDataChannel",
        "ec2messages:AcknowledgeMessage",
        "ec2messages:DeleteMessage",
        "ec2messages:FailMessage",
        "ec2messages:GetEndpoint",
        "ec2messages:GetMessages",
        "ec2messages:SendReply",
      ]
      Resource = ["*"]
    }
  }

  # Instance metadata: IMDSv2 only, on the build server and stamped on the AMI.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  imds_support = "v2.0"

  # The image. The account encrypts EBS by default (Lab 1), so the snapshot
  # is encrypted without setting encrypt_boot here.
  ami_name        = local.image_name
  ami_description = "Lab 2 web server: AL2023 arm64 + OS updates + Ansible baseline and webapp (${local.app_version})"
  tags            = merge(local.common_tags, { Name = local.image_name, SourceAMI = "{{ .SourceAMI }}", AppVersion = local.app_version, HealthFault = var.health_fault ? "true" : "false" })
  snapshot_tags   = merge(local.common_tags, { Name = local.image_name })
  run_tags        = merge(local.common_tags, { Name = "olaolu-dev-packer-build" })
}

build {
  name    = "lab2-web"
  sources = ["source.amazon-ebs.web"]

  # 1. OS security updates (patching happens here, never on running servers: ADR-002).
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo dnf -y upgrade",
      "sudo dnf clean all",
    ]
  }

  # 2. The Phase 2 playbook: baseline hardening + webapp.
  provisioner "ansible" {
    playbook_file   = "${path.root}/../ansible/playbook.yml"
    galaxy_file     = "${path.root}/../ansible/requirements.yml"
    user            = "ec2-user"
    extra_arguments = ["--extra-vars", "webapp_version=${local.app_version} webapp_health_fault=${var.health_fault}"]
  }

  # 3. Verify on the real OS what the container test could not prove.
  # Each check ends in "|| exit 1": under set -e, a failing "test ... && echo"
  # does NOT stop the script, so it could pass silently (found in Phase 5).
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo '== webapp service'; systemctl is-enabled webapp; systemctl is-active webapp",
      "echo '== /health (expect ${var.health_fault ? 500 : 200})'; code=$(curl -s -o /dev/null -w '%%{http_code}' http://127.0.0.1:8080/health); echo $code; [ \"$code\" = ${var.health_fault ? 500 : 200} ] || exit 1",
      "echo '== auditd'; systemctl is-enabled auditd; systemctl is-active auditd",
      "echo '== sshd and sshd.socket (expect masked)'; for u in sshd.service sshd.socket; do s=$(systemctl is-enabled $u || true); echo \"$u $s\"; [ \"$s\" = masked ] || exit 1; done",
      "echo '== kernel settings'; sysctl net.ipv4.ip_forward net.ipv4.tcp_syncookies kernel.randomize_va_space",
      "echo '== IMDSv2 (token required)'; TOKEN=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60'); curl -fsS -H \"X-aws-ec2-metadata-token: $TOKEN\" http://169.254.169.254/latest/meta-data/instance-type; echo",
      "echo '== IMDSv1 refused (expect 401)'; curl -s -o /dev/null -w '%%{http_code}\\n' http://169.254.169.254/latest/meta-data/instance-type",
    ]
  }

  # 4. Leave nothing build-specific in the image: Packer's temporary login key
  # and cloud-init's record of the build server's boot (Phase 5, p5-04).
  provisioner "shell" {
    inline = [
      "rm -f /home/ec2-user/.ssh/authorized_keys",
      "sudo rm -f /root/.ssh/authorized_keys",
      "sudo cloud-init clean --logs",
    ]
  }

  # A record of what was built (AMI ID, time); git-ignored.
  post-processor "manifest" {
    output     = "${path.root}/manifest.json"
    strip_path = true
  }
}
