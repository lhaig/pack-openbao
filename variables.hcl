// -----------------------------------------------------------------------------
// General
// -----------------------------------------------------------------------------

variable "job_name" {
  description = "The name to use for the job. Defaults to pack name."
  type        = string
  default     = ""
}

variable "region" {
  description = "The region where the job should be placed."
  type        = string
  default     = ""
}

variable "datacenters" {
  description = "A list of datacenters in the region which are eligible for task placement."
  type        = list(string)
  default     = ["*"]
}

variable "count" {
  description = "The number of OpenBao servers to run. Must be 1, 3 or 5 (raft needs an odd number of voters)."
  type        = number
  default     = 1
}

// -----------------------------------------------------------------------------
// OpenBao
// -----------------------------------------------------------------------------

variable "image" {
  description = "The container image repository."
  type        = string
  default     = "openbao/openbao"
}

variable "openbao_version" {
  description = "The OpenBao image tag. Pinned; latest is refused."
  type        = string
  default     = "2.7.3"
}

variable "nomad_var_path" {
  description = "Path of the Nomad Variable that holds the secrets. Defaults to nomad/jobs/<job name>. Keys: tls_cert, tls_key and tls_ca (PEM), unless tls_disable is true; static_seal_key, and static_seal_previous_key while static_seal_previous_key_id is set (base64 or hex, no newline), with seal_type static; transit_seal_token (no newline), and transit_seal_ca (PEM) when transit_tls_ca is true, with seal_type transit."
  type        = string
  default     = ""
}

variable "tls_disable" {
  description = "Disable TLS on the API listener. For testing only; allowed only with count = 1."
  type        = bool
  default     = false
}

variable "volume_source" {
  description = "Volume name for raft data. host: the host volume name, which must exist on exactly count nodes (one per alloc); use csi if more nodes are eligible. csi: the base name; per_alloc adds an index, so volumes <volume_source>[0] to [count-1] must exist."
  type        = string
  default     = "openbao-data"
}

variable "volume_type" {
  description = "host (a Nomad host volume with the same name on every node) or csi (CSI volumes named <volume_source>[0..count-1], one per alloc)"
  type        = string
  default     = "host"
}

variable "tls_servername" {
  description = "Server name nodes check on each other's certificate when joining over the API. Empty means connect and verify by IP, so the certificate needs IP SANs (the -active check already needs them)."
  type        = string
  default     = ""
}

// -----------------------------------------------------------------------------
// Traefik
// -----------------------------------------------------------------------------

variable "traefik_host" {
  description = "Hostname for a Traefik TCP router with TLS passthrough (HostSNI). Empty means no Traefik tags. The OpenBao certificate must include it as a SAN."
  type        = string
  default     = ""
}

variable "traefik_entrypoint" {
  description = "Traefik entrypoint for the TCP router (nomad-traefik names its TLS entrypoint https). Only with traefik_host."
  type        = string
  default     = "https"
}

// -----------------------------------------------------------------------------
// Seal
// -----------------------------------------------------------------------------

variable "seal_type" {
  description = "shamir (default, manual unseal, no seal block), static (auto-unseal from a key held in the Nomad Variable) or transit (auto-unseal through a transit mount on another OpenBao or Vault; token from the Nomad Variable)."
  type        = string
  default     = "shamir"
}

variable "static_seal_key_id" {
  description = "Id of the current static seal key. Required when seal_type is static; letters, digits, dot, underscore and hyphen only."
  type        = string
  default     = ""
}

variable "static_seal_previous_key_id" {
  description = "Id of the previous static seal key, set only while rotating. Needs the Nomad Variable item static_seal_previous_key. Must differ from static_seal_key_id."
  type        = string
  default     = ""
}

variable "transit_address" {
  description = "URL of the transit server, host and optional port, no path. Required when seal_type is transit. Must be https:// unless tls_disable is true."
  type        = string
  default     = ""
}

variable "transit_mount_path" {
  description = "Mount path of the transit secrets engine on the transit server. Only with seal_type transit."
  type        = string
  default     = "transit/"
}

variable "transit_key_name" {
  description = "Name of the transit key used to wrap the root key. Required when seal_type is transit; letters, digits, dot, underscore and hyphen only."
  type        = string
  default     = ""
}

variable "transit_namespace" {
  description = "Namespace of the transit mount on the transit server. Optional; only with seal_type transit."
  type        = string
  default     = ""
}

variable "transit_tls_server_name" {
  description = "Server name used to verify the transit server certificate. Optional; only with seal_type transit."
  type        = string
  default     = ""
}

variable "transit_tls_ca" {
  description = "When true, the Nomad Variable item transit_seal_ca is written to secrets/ and set as tls_ca_cert, in addition to the system roots. Only with seal_type transit."
  type        = bool
  default     = false
}
