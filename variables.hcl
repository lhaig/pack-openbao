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
  description = "The number of OpenBao servers to run."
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
