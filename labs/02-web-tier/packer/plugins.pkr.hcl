# Packer plugins for the Lab 2 golden image.
# `packer init .` downloads them (official plugins come from releases.hashicorp.com).
# Versions checked against the plugin release pages on 2026-12-08.
packer {
  required_version = ">= 1.14.0"

  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = ">= 1.8.4"
    }
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = ">= 1.1.6"
    }
  }
}
