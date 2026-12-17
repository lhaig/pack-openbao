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
  description = "The OpenBao image tag. Pinned; never use latest."
  type        = string
  default     = "2.7.3"
}

variable "nomad_var_path" {
  description = "Path of the Nomad Variable that holds the secrets. Defaults to nomad/jobs/<job name>. Required keys: tls_cert, tls_key and tls_ca (PEM), unless tls_disable is true."
  type        = string
  default     = ""
}

variable "tls_disable" {
  description = "Disable TLS on the API listener. For testing only; allowed only with count = 1."
  type        = bool
  default     = false
}

variable "volume_source" {
  description = "Volume name for raft data. host: the host volume name, which must exist on every node that can run the job. csi: the base name; per_alloc adds an index, so volumes <volume_source>[0] to [count-1] must exist."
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
