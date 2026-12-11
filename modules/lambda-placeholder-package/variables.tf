variable "name" {
  description = "File name, without .zip, of the archive written under the module's .build directory. Give each caller a distinct name so two module instances never write the same file during one plan."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", var.name))
    error_message = "name must be 1 to 128 letters, digits, dots, underscores or hyphens, starting with a letter or digit."
  }
}
