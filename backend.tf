terraform {
  backend "s3" {
    bucket         = "terraform-assignment3-4e2f8597"  # Replace after creation
    key            = "terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-assignment3-locks"
    encrypt        = true
  }
}