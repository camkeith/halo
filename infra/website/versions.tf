# Pinned Terraform and AWS provider (add-website D30, D37). No backend block: the
# state is local and gitignored until the owner moves it to a remote backend (K18).
terraform {
  required_version = "= 1.17.2"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.74.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project = "halo-website"
    }
  }
}
