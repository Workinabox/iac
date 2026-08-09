# ---------------------------------------------------------------------------
# Xen Orchestra connection
# ---------------------------------------------------------------------------
variable "xoa_url" {
  type        = string
  description = "Xen Orchestra websocket URL, e.g. wss://xoa.lan"
}

variable "xoa_token" {
  type        = string
  description = "Xen Orchestra API token"
  sensitive   = true
}

variable "xoa_insecure" {
  type        = string
  description = "Set to \"true\" to skip TLS verification (self-signed XOA cert)"
  default     = "false"
}

# ---------------------------------------------------------------------------
# Pool inventory (names must exist in your XO)
# ---------------------------------------------------------------------------
variable "template_name" {
  type        = string
  description = "Name of the Ubuntu 24.04 cloud-init template in XO"
}

variable "network_name" {
  type        = string
  description = "Name of the XO network to attach the VM to"
}

variable "storage_repository" {
  type        = string
  description = "Name of the storage repository (SR) for the VM disk"
}

# ---------------------------------------------------------------------------
# VM sizing
# ---------------------------------------------------------------------------
variable "hostname" {
  type        = string
  description = "VM name label and guest hostname"
  default     = "workinabox"
}

variable "vcpus" {
  type    = number
  default = 4
}

variable "memory_gb" {
  type    = number
  default = 8
}

variable "disk_gb" {
  type    = number
  default = 40
}

# ---------------------------------------------------------------------------
# Networking (static LAN IP)
# ---------------------------------------------------------------------------
variable "host_ip" {
  type        = string
  description = "Static LAN IP for the VM (outside the router DHCP pool)"
}

variable "cidr_prefix" {
  type        = number
  description = "LAN subnet prefix length, e.g. 24"
  default     = 24
}

variable "gateway" {
  type        = string
  description = "LAN default gateway"
}

variable "dns_servers" {
  type        = list(string)
  description = "DNS resolvers for the guest"
  default     = ["1.1.1.1", "9.9.9.9"]
}

variable "wait_for_ip_cidr" {
  type        = string
  description = "Terraform waits until the VM reports an IPv4 in this CIDR (guest-tools required). 0.0.0.0/0 = any."
  default     = "0.0.0.0/0"
}

variable "ssh_authorized_key" {
  type        = string
  description = "Public SSH key injected for the ubuntu user"
}

variable "ssh_pubkey" {
  type        = string
  description = "Demo SSH public key baked into the microVM guest images (the `wiab` login user's authorized_keys). Passed as the SSH_PUBKEY Docker build ARG in images.yml; threaded here so the host provisioning can reference it. Defaults to ssh_authorized_key when left empty (see main.tf)."
  default     = ""
}

# ---------------------------------------------------------------------------
# Application config
# ---------------------------------------------------------------------------
variable "domain" {
  type        = string
  description = "FQDN served by nginx, e.g. workinabox.gos.dk"
}

variable "letsencrypt_email" {
  type        = string
  description = "Contact email for Let's Encrypt registration"
}

variable "announced_address" {
  type        = string
  description = "Address WebRTC/mediasoup announces to clients (public WAN IP if served via NAT, else host_ip)"
}

variable "backend_repo" {
  type        = string
  description = "GitHub owner/repo for the backend release"
  default     = "Workinabox/backend"
}

variable "frontend_repo" {
  type        = string
  description = "GitHub owner/repo for the frontend release"
  default     = "Workinabox/frontend"
}

variable "backend_version" {
  type        = string
  description = "Backend release to deploy: a tag like v0.2.0, or \"latest\". Bump + apply to update in place (no VM rebuild)."
  default     = "latest"
}

variable "frontend_version" {
  type        = string
  description = "Frontend release to deploy: a tag like v0.2.0, or \"latest\". Bump + apply to update in place (no VM rebuild)."
  default     = "latest"
}

variable "ssh_private_key_path" {
  type        = string
  description = "Path to the private key matching ssh_authorized_key, used for the in-place deploy over SSH"
  default     = "~/.ssh/id_rsa"
}

# ---------------------------------------------------------------------------
# Persistence (local PostgreSQL on the VM)
# ---------------------------------------------------------------------------
variable "db_provision_version" {
  type        = string
  description = "Bump this to re-run the PostgreSQL provisioning over SSH (install/config) without recreating the VM."
  default     = "v1"
}

variable "db_password" {
  type        = string
  description = <<-EOT
    Password for the local 'wiab' Postgres role (localhost-only; not network-exposed).
    No default: a shared, memorable one ships to every deployment that forgets to set it, and
    it ends up in DATABASE_URL inside /etc/wiab/wiab.env. Generate one, e.g.
    `openssl rand -base64 24 | tr -d '/+=' | cut -c1-32`.
  EOT
  sensitive   = true

  validation {
    # Long enough not to be guessable, and constrained to a charset that survives being
    # interpolated into a DATABASE_URL and a shell-sourced env file (see L19).
    condition     = length(var.db_password) >= 16 && can(regex("^[A-Za-z0-9._~-]+$", var.db_password))
    error_message = "db_password must be at least 16 characters of [A-Za-z0-9._~-] (no shell or URL metacharacters)."
  }
}

variable "rtc_min_port" {
  type        = number
  description = "Lowest UDP port mediasoup may bind for WebRTC transports. Must match the backend's WIAB_MEDIASOUP_MIN_PORT; the firewall opens exactly this range."
  default     = 40000
}

variable "rtc_max_port" {
  type        = number
  description = "Highest UDP port mediasoup may bind. Two transports per peer, so the default range carries ~500 concurrent peers."
  default     = 40999

  validation {
    condition     = var.rtc_max_port > var.rtc_min_port
    error_message = "rtc_max_port must be above rtc_min_port."
  }
}

variable "ssh_admin_cidr" {
  type        = string
  description = <<-EOT
    Source CIDR permitted to reach SSH, e.g. "192.168.1.0/24". Empty means any source, which
    is only appropriate when port 22 is not reachable from the internet — the example
    announced_address is a public IP, so check before leaving it unset.
  EOT
  default     = ""

  validation {
    condition     = var.ssh_admin_cidr == "" || can(cidrnetmask(var.ssh_admin_cidr))
    error_message = "ssh_admin_cidr must be empty or a valid CIDR, e.g. 192.168.1.0/24."
  }
}

# ---------------------------------------------------------------------------
# Local models (Llama LLM, Whisper STT). Files live in Azure blob storage and are
# fetched via azcopy into ${wiab_data_dir}/models by wiab-deploy — on first boot and
# on every in-place deploy. The backend only reads them. Changing the `models` map
# (add/remove an entry, change a filename, flip enabled) re-fetches on the next apply.
# Filenames are treated as IMMUTABLE: new weights ⇒ new filename (never overwrite a blob).
# ---------------------------------------------------------------------------
variable "wiab_data_dir" {
  type        = string
  description = "On-disk data directory holding model files under <dir>/models."
  default     = "/var/lib/wiab"
}

variable "wiab_models_url" {
  type        = string
  description = "Azure blob container URL WITH an embedded SAS token query string, e.g. https://<acct>.blob.core.windows.net/<container>?<SAS>. Read only by the deploy/fetch step, never by the app. Empty disables model fetching."
  default     = ""
  sensitive   = true
}

variable "models" {
  type = map(object({
    enabled = bool
    file    = string
  }))
  default     = {}
  description = <<-EOT
    Local models keyed by UPPERCASE role. Each key maps to the env vars the backend reads:
    role LLAMA -> WIAB_LLAMA_ENABLED + WIAB_LLAMA_MODEL_FILE. `file` is the immutable filename
    in the Azure container (and under <wiab_data_dir>/models). `enabled` toggles the model
    without removing its entry. Example:
      models = {
        LLAMA   = { enabled = true, file = "gemma-3-1b-it-Q4_K_M.gguf" }
        WHISPER = { enabled = true, file = "ggml-base.en.bin" }
      }
  EOT
}

# ---------------------------------------------------------------------------
# Identity / auth / email. Written to /etc/wiab/wiab.env (the systemd
# EnvironmentFile) over SSH and in-place updatable — edit and `terraform apply`,
# no VM rebuild. Google and OIDC turn on automatically once their credentials are
# non-empty (see locals in main.tf); leave blank to keep them off.
# ---------------------------------------------------------------------------
variable "auth_local_signup" {
  type        = bool
  description = "Enable local email+password signup (WIAB_AUTH_LOCAL_SIGNUP)."
  default     = true
}

variable "email_from" {
  type        = string
  description = "From address for transactional email — must be a domain verified in Resend."
  default     = "no-reply@workinabox.ai"
}

variable "resend_api_key" {
  type        = string
  description = "Resend API key (RESEND_API_KEY). Empty = email logs the link only, no send."
  default     = ""
  sensitive   = true
}

variable "owner_password" {
  type        = string
  description = <<-EOT
    Password seeded for the bootstrap Owner (WIAB_DEV_OWNER_PASSWORD). The backend refuses
    to start on an empty store with a non-local base URL unless this is set, and only
    consumes it while the store is empty — changing it later does NOT change the live
    owner credential. No default for the same reason as db_password.
  EOT
  sensitive   = true

  validation {
    # Same charset rationale as db_password: the value passes through a single-quoted
    # remote-exec echo and a systemd EnvironmentFile, so no shell or quoting metacharacters.
    condition     = length(var.owner_password) >= 16 && can(regex("^[A-Za-z0-9._~-]+$", var.owner_password))
    error_message = "owner_password must be at least 16 characters of [A-Za-z0-9._~-] (no shell or quoting metacharacters)."
  }
}

variable "google_client_id" {
  type        = string
  description = "Google OAuth client ID. Set together with google_client_secret to enable Google sign-in."
  default     = ""
}

variable "google_client_secret" {
  type        = string
  description = "Google OAuth client secret."
  default     = ""
  sensitive   = true
}

variable "oidc_issuer" {
  type        = string
  description = "Enterprise OIDC issuer URL (e.g. Microsoft Entra). Set with client id+secret to enable."
  default     = ""
}

variable "oidc_client_id" {
  type        = string
  description = "Enterprise OIDC client ID."
  default     = ""
}

variable "oidc_client_secret" {
  type        = string
  description = "Enterprise OIDC client secret."
  default     = ""
  sensitive   = true
}

variable "git_root" {
  type        = string
  description = "Durable directory for hosted git repos (WIAB_GIT_ROOT). Default keeps repos off /tmp."
  default     = "/var/lib/wiab/git"
}

# ---------------------------------------------------------------------------
# Sandbox VM images (Firecracker microVM templates). The base + role rootfs images
# and the guest kernel are built in CI, stored in Azure blob, and fetched via azcopy
# into <wiab_data_dir>/images by wiab-deploy — on first boot and on every in-place
# deploy. Bump `vm_images_version` to re-fetch after rebuilding an image. See
# images/ for the builder and docs/SANDBOX_VM.md for the design.
# ---------------------------------------------------------------------------
variable "wiab_images_url" {
  type        = string
  description = "Azure blob container URL WITH an embedded SAS token query string holding the microVM images (base.ext4, developer.ext4, vmlinux, initramfs). Same shape as wiab_models_url. Empty disables image fetching."
  default     = ""
  sensitive   = true
}

variable "vm_image_files" {
  type        = list(string)
  description = "Filenames to fetch from wiab_images_url into <wiab_data_dir>/images. The role rootfs images plus the pinned guest kernel + initramfs."
  default     = ["base.ext4", "developer.ext4", "vmlinux", "initramfs"]
}

variable "vm_images_version" {
  type        = string
  description = "Bump this after rebuilding/re-uploading images to re-fetch them on the next apply (filenames are stable, so a version bump is what signals a refresh)."
  default     = "v1"
}

variable "microvm_subnet" {
  type        = string
  description = "CIDR the host NATs for Firecracker microVM tap devices (host-side guest networking). Per-VM taps within it are created by the runtime; provision.sh sets up IP forwarding + masquerade for this range."
  default     = "172.16.0.0/24"
}

# ---------------------------------------------------------------------------
# Firecracker smoke-test artifacts (bump as upstream rotates them)
# ---------------------------------------------------------------------------
variable "fc_test_kernel_url" {
  type        = string
  description = "URL to an uncompressed vmlinux for the Firecracker boot smoke test"
  default     = "https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/v1.10/x86_64/vmlinux-5.10.223"
}

variable "fc_test_rootfs_url" {
  type        = string
  description = "URL to an ext4 rootfs for the Firecracker boot smoke test"
  default     = "https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/v1.10/x86_64/ubuntu-22.04.ext4"
}
