terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "gha-ci-lab-tfstate-880561240946"
    key          = "staging/vm-stack.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true # S3-native state locking, no DynamoDB table needed
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "gha-ci-lab"
      Environment = var.environment
      Owner       = var.owner
      ManagedBy   = "terraform"
      ExpiresOn   = var.expires_on
      Repo        = "AlinaPavlenk18/github-actions//infra/staging"
    }
  }
}