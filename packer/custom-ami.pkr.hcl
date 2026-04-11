packer {
  required_plugins {
    amazon = {
      version = ">= 1.2.8"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "ami_name" {
  type    = string
  default = "custom-nginx-ami"
}

source "amazon-ebs" "ubuntu" {
  region        = var.aws_region
  source_ami_filter {
    filters = {
      name                = "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    most_recent = true
    owners      = ["099720109477"]  # Canonical
  }
  instance_type = "t3.micro"
  ssh_username  = "ubuntu"
  ami_name      = "${var.ami_name}-${formatdate("YYYYMMDDhhmmss", timestamp())}"
  tags = {
    Name        = var.ami_name
    Environment = "dev"
  }
}

build {
  sources = ["source.amazon-ebs.ubuntu"]

  provisioner "shell" {
    inline = [
      "sudo apt-get update -y",
      "sudo apt-get install -y nginx curl",
      "sudo systemctl start nginx",
      "sudo systemctl enable nginx",
      "echo '<h1>Welcome from Packer-built AMI</h1>' | sudo tee /var/www/html/index.html",
      "sudo mkdir -p /var/www/html",
      "sudo chown -R ubuntu:ubuntu /var/www/html"
    ]
  }
}