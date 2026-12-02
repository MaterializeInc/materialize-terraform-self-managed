variable "project_id" {
  description = "The ID of the project where resources will be created"
  type        = string
  nullable    = false
}

variable "region" {
  description = "The region where resources will be created"
  type        = string
  nullable    = false
}

variable "prefix" {
  description = "Prefix to be used for resource names"
  type        = string
  nullable    = false
}

variable "service_account" {
  description = "The email of the service account to grant access to the bucket"
  type        = string
  nullable    = false
}

variable "labels" {
  description = "Labels to apply to resources"
  type        = map(string)
  default     = {}
}


variable "versioning" {
  description = "Enable bucket versioning. This should be enabled for production deployments."
  type        = bool
  default     = true
  nullable    = false
}

variable "lifecycle_rules" {
  description = "List of lifecycle rules to configure"
  type = list(object({
    action = object({
      type          = string
      storage_class = optional(string)
    })
    condition = object({
      age                        = optional(number)
      created_before             = optional(string)
      with_state                 = optional(string)
      num_newer_versions         = optional(number)
      days_since_noncurrent_time = optional(number)
    })
  }))
  nullable = false
  # Matches Materialize Cloud: no storage-class tiering. Persist reads every
  # surviving blob on restart, so colder classes only add retrieval fees.
  default = [
    {
      action    = { type = "AbortIncompleteMultipartUpload" }
      condition = { age = 1 }
    }
  ]
}

variable "version_ttl" {
  description = "Delete noncurrent object versions after this many days. Restoring a metadata database backup needs every blob that backup references, so keep this longer than the database's backup retention. Null disables the rule."
  type        = number
  default     = 30
}

variable "force_destroy" {
  description = "Let Terraform delete the bucket while it still holds objects. Set to false to protect the data: the bucket then has to be emptied before it can be destroyed."
  type        = bool
  default     = true
  nullable    = false
}
