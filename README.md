# DevOps Assignment 3

## Group Members
- Sonia Jalal (22F-3712) – Tasks: VPC, S3, Packer
- Khushbakht (22F-3630) – Tasks: Security, EC2, ASG, ALB

## Prerequisites
- AWS CLI configured
- Terraform ≥1.5, Packer ≥1.9

## How to Deploy
1. Clone repo.
2. Copy `terraform.tfvars.example` to `terraform.tfvars` and fill values (your IP, key path).
3. Run `terraform init`
4. Run `terraform plan`
5. Run `terraform apply`

## How to Build Custom AMI
```bash
cd packer
packer init .
packer build custom-ami.pkr.hcl