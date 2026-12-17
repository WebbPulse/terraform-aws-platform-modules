terraform {
  required_version = ">= 1.11"

  required_providers {
    stripe = {
      source  = "stripe/stripe"
      version = "0.4.0"
    }
  }
}
