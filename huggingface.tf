# Hugging Face model cache for the llmbox GPU node's pods.
#
# The blob store lives on its own disk: a 400 GB iSCSI LUN on the NAS, attached by Proxmox
# to LXC 203 as mount point mp0 (/opt/nexus/nexus-data/blobs-hf in the LXC, /nexus-data/blobs-hf
# in the nexus container). See README "Hugging Face". If the mount is missing, Nexus creates
# the directory on the 50 GB rootfs instead, so check `df` in the LXC before applying.
#
# The proxy repository itself (huggingface-proxy) is made by hand: datadrivers/nexus 3.0.1
# has no Hugging Face repository resource.
resource "nexus_blobstore_file" "huggingface" {
  name = "huggingface"
  path = "/nexus-data/blobs-hf"

  # Goes "unhealthy" (and shows in the UI and status checks) when less than 20 GB is left on
  # the LUN. A soft quota only warns; Nexus keeps writing.
  soft_quota {
    type  = "spaceRemainingQuota"
    limit = 20 * 1000 * 1000 * 1000
  }
}

# Read access to huggingface-proxy (made by hand, so referenced by name). Nexus creates the
# nx-repository-view-huggingface-<repo>-* privileges automatically with the repository.
locals {
  huggingface_proxy_privilege = "nx-repository-view-huggingface-huggingface-proxy"
}

resource "nexus_security_role" "huggingface_pull" {
  roleid      = "huggingface-pull"
  name        = "huggingface-pull"
  description = "Download models and datasets through huggingface-proxy"
  privileges = [
    "${local.huggingface_proxy_privilege}-browse",
    "${local.huggingface_proxy_privilege}-read",
  ]
}

resource "random_password" "hf_pull" {
  length  = 32
  special = false
}

# Used by the pods on llmbox. They don't send this password: they send a Nexus-issued
# Hugging Face token as HF_TOKEN (GET <repo-url>/api/token with this user's password, see README).
resource "nexus_security_user" "hf_pull" {
  userid    = "hf-pull"
  firstname = "llmbox"
  lastname  = "Hugging Face pull"
  email     = "hf-pull@nexus.local"
  password  = random_password.hf_pull.result
  roles     = [nexus_security_role.huggingface_pull.roleid]
  status    = "active"
}

output "hf_pull_password" {
  description = "Password of the hf-pull Nexus user."
  value       = random_password.hf_pull.result
  sensitive   = true
}
