variable "vpc_id" {}
variable "environment" {}
variable "my_ip" {
  description = "Your public IP address (with /32)"
  type        = string
}