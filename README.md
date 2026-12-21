# Nexus configuration (OpenTofu)

OpenTofu configuration for the homelab Nexus Repository (Community Edition, LXC 203 on
Proxmox, `http://192.168.1.204:8081`): repositories, roles and service users.

Nexus itself (the LXC and its docker-compose) is set up by hand; this repo only manages
what lives *inside* Nexus. Anything not declared here (for example the repositories
Renovate already uses) is left alone.

## Layout

| File | Manages |
|---|---|
| `docker.tf` | `docker-hosted`: a hosted Docker/OCI registry with path-based routing, so images are `192.168.1.204:8081/docker-hosted/<image>:<tag>` on the normal port. Tags are immutable (`ALLOW_ONCE`); images older than 14 days are deleted (see Cleanup). |
| `security.tf` | `docker-hosted-pull` / `docker-hosted-push` roles and the service users `ci-push` and `k8s-pull`, with generated passwords |
| `huggingface.tf` | Blob store `huggingface` on its own iSCSI disk, for the Hugging Face proxy (the repository itself is made by hand, see Hugging Face) |
| `realms.tf` | The **complete** list of active security realms: Local Authenticating + Docker Bearer Token (needed by Docker/Podman clients, see the comment there). Removing a realm here switches it off. |
| `terraform.tf` | Backend, providers, the Nexus connection variables |

State lives in S3 (`milanoid-labs-terraform-tofu-state`, key
`nexus-config-terraform/terraform.tfstate`). CI's AWS roles for it are managed centrally
in `milanoid-labs-terraform/bootstrap/aws-oidc/tofu_repos.tf`.

## Cleanup

`docker-hosted` deletes images pushed more than 14 days ago, through the cleanup policy
`docker-hosted-14d`. The `datadrivers/nexus` provider can attach a policy to a repository
(`docker.tf`) but can't create one or schedule tasks, so these were set up by hand in the UI
(Settings → Repository → Cleanup Policies, and System → Tasks):

| What | Setting |
|---|---|
| Cleanup policy `docker-hosted-14d` | Format `docker`, Component Age: published before **14** days, nothing else |
| Task "Cleanup service" (Nexus creates it) | daily: runs every policy, soft-deletes the matching images |
| Task "Docker - Delete unused manifests and images" | daily after the cleanup: deletes the layers no remaining image uses |
| Task "Admin - Compact blob store" (`default`) | daily after that: frees the disk space the deleted blobs used |

The policy must exist before `docker.tf` is applied with its name.

Nothing protects the image in use: `VM_IMAGE` in homelab-cluster has to point at an image
younger than 14 days, or the runner VMs can no longer pull it. Tags are immutable
(`ALLOW_ONCE`), so a deleted image can't be pushed again under the same tag; build a new one.

## Hugging Face

`huggingface-proxy` caches models and datasets from `https://huggingface.co` for the pods
on the GPU node `llmbox`. Needs Nexus >= 3.95 (upstream bearer token).

| What | Where |
|---|---|
| Disk | 400 GB thin iSCSI LUN `proxmox-nexus-hf` on the NAS (DSM host `proxmox` has Read/Write on it only), logged in by open-iscsi on the Proxmox host (default target, IPv4 portal, `node.startup=automatic`) → LVM storage `nas-nexus-hf` → LXC 203 `mp0` (`/opt/nexus/nexus-data/blobs-hf`, 398 GB ext4, `backup=0`). It's a cache: not in vzdump or Hyper Backup. The LUN doesn't support UNMAP, so deleted blobs don't shrink it on the NAS. |
| Blob store `huggingface` | `huggingface.tf`, path `/nexus-data/blobs-hf`, soft quota 20 GB remaining |
| Realm `HuggingFaceToken` | `realms.tf` |
| Repository `huggingface-proxy` | **by hand** (the provider has no Hugging Face resource), in the **classic UI**: Settings → Repository → Repositories → Create → huggingface (proxy); remote `https://huggingface.co`, blob store `huggingface`, HTTP auth **Preemptive Bearer Token** = a read-only HF token, connection timeout 120 s, Xet off. The new UI in 3.99.2 sends auth type `bearer`, which the backend rejects ("Unknown AuthenticationConfiguration type: bearer"); the REST API (`POST /v1/repositories/huggingface/proxy`, `"authentication": {"type": "bearerToken", ...}`) works too. |
| Cleanup | **by hand**: policy `huggingface-90d` (Settings → Repository → Cleanup Policies; format huggingface, *Last downloaded* before **90** days), attached to `huggingface-proxy` in the classic UI (repository edit keeps the bearer token; a REST `PUT` would need it again, the GET doesn't return it). The daily "Cleanup service" task soft-deletes the matches; task "huggingface: compact blob store" (daily 02:30 UTC, made via `POST /v1/tasks`, `startDate` in epoch **milliseconds**) frees the space. The NAS LUN doesn't shrink (no UNMAP); freed space is reused by Nexus. |
| Role `huggingface-pull`, user `hf-pull` | `huggingface.tf`; password: `tofu output -raw hf_pull_password` |

Clients (huggingface_hub, transformers, vLLM):

```sh
export HF_ENDPOINT=http://192.168.1.204:8081/repository/huggingface-proxy
export HF_TOKEN=<Nexus token: curl -u hf-pull:<password> $HF_ENDPOINT/api/token>
export HF_HUB_DISABLE_XET=1          # Nexus doesn't proxy Xet
export HF_HUB_DOWNLOAD_TIMEOUT=300   # Nexus caches the whole file before it answers
export HF_HUB_ETAG_TIMEOUT=1800
```

The first download of a big file can time out while Nexus is still fetching it; retry.

## Credentials

OpenTofu logs in as the Nexus user `tofu` (role `nx-admin`). It was created by hand once
(bootstrap: tofu can't create the account it logs in with); the built-in `admin` stays
personal.

- CI: repo secrets `TF_VAR_NEXUS_USERNAME` / `TF_VAR_NEXUS_PASSWORD`.
- Locally: `source ~/.config/nexus-config-terraform.env` (mode 600; sets the two
  `TF_VAR_nexus_*` variables and `AWS_PROFILE=milanoid`).

Service user passwords are generated by `random_password` and exist only in state:

```sh
tofu output -raw ci_push_password    # -> kubevirt-scaleset repo secret
tofu output -raw k8s_pull_password   # -> /etc/rancher/k3s/registries.yaml on kubevirt01
```

Rotate one with `tofu apply -replace=random_password.<name>`, then update its consumer.

## Workflow

PR → `Tofu Plan` posts the plan as a PR comment → merge → `Tofu Apply` on `main`.
`main` is protected by a ruleset (PR required), managed in `milanoid-labs-terraform`.

CI runs on `homelab-runners`: Nexus is only reachable on the LAN, so GitHub-hosted runners
can't plan or apply this repo. Nexus is plain HTTP, so the `tofu` credentials cross the
LAN unencrypted.

## Using docker-hosted

```sh
# Docker/containerd must treat the registry as insecure (HTTP), e.g. Docker daemon.json:
#   "insecure-registries": ["192.168.1.204:8081"]
docker login 192.168.1.204:8081 -u ci-push
docker push 192.168.1.204:8081/docker-hosted/<image>:<tag>
```
