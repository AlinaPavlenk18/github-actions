variable "region" {
  description = "AWS region"
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Environment name, used in resource names and tags"
  type        = string
  default     = "staging"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "dns_zone" {
  description = "Route 53 hosted zone delegated from the main domain (created in bootstrap)"
  type        = string
  default     = "lab.alina-test.pp.ua"
}

variable "hostname" {
  description = "Host label inside dns_zone"
  type        = string
  default     = "staging"
}

variable "app_image" {
  description = "Container image of the app"
  type        = string
  default     = "ghcr.io/alinapavlenk18/gha-ci-lab:latest"
}