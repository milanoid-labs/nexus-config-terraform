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
