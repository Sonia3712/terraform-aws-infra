module "vpc" {
  source = "./modules/vpc"

  vpc_cidr             = var.vpc_cidr
  public_subnet_cidrs  = var.public_subnet_cidrs
  private_subnet_cidrs = var.private_subnet_cidrs
  availability_zones   = var.availability_zones
  environment          = var.environment
}
module "security" {
  source = "./modules/security"

  vpc_id      = module.vpc.vpc_id
  environment = var.environment
  my_ip       = var.my_ip
}
resource "aws_key_pair" "assignment_key" {
  key_name   = var.key_name
  public_key = file(var.public_key_path)
}
locals {
  web_user_data = <<-EOF
#!/bin/bash
yum update -y
yum install -y nginx
systemctl start nginx
systemctl enable nginx
INSTANCE_ID=$(curl -s http://169.254.169.254/latest/meta-data/instance-id)
echo "<h1>Hello from instance $INSTANCE_ID</h1>" > /usr/share/nginx/html/index.html
EOF

  db_user_data = <<-EOF
#!/bin/bash
yum update -y
EOF
}

module "web_instance" {
  source = "./modules/compute"

  ami_id               = var.ami_id
  instance_type        = var.instance_type
  subnet_id            = module.vpc.public_subnet_ids[0]
  security_group_ids   = [module.security.web_sg_id]
  key_name             = aws_key_pair.assignment_key.key_name
  user_data_script     = local.web_user_data
  environment          = var.environment
  instance_name        = "web-server"
}

module "db_instance" {
  source = "./modules/compute"

  ami_id               = var.ami_id
  instance_type        = var.instance_type
  subnet_id            = module.vpc.private_subnet_ids[0]
  security_group_ids   = [module.security.db_sg_id]
  key_name             = aws_key_pair.assignment_key.key_name
  user_data_script     = local.db_user_data
  environment          = var.environment
  instance_name        = "db-server"
}
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "terraform_state" {
  bucket = "terraform-assignment3-${random_id.bucket_suffix.hex}"
  force_destroy = true   # Allow deletion even if not empty (for demo)
}

# Enable versioning
resource "aws_s3_bucket_versioning" "state_versioning" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Server-side encryption (AES-256)
resource "aws_s3_bucket_server_side_encryption_configuration" "state_encryption" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Block public access
resource "aws_s3_bucket_public_access_block" "state_public_access" {
  bucket = aws_s3_bucket.terraform_state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}



# IAM role that EC2 can assume
resource "aws_iam_role" "ec2_s3_role" {
  name = "${var.environment}-ec2-s3-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })
}

# Policy allowing read/write to the specific S3 bucket
resource "aws_iam_policy" "s3_access" {
  name        = "${var.environment}-s3-access"
  description = "Allow read/write to assignment S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:ListBucket",
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject"
        ]
        Resource = [
          aws_s3_bucket.terraform_state.arn,
          "${aws_s3_bucket.terraform_state.arn}/*"
        ]
      }
    ]
  })
}

# Attach policy to role
resource "aws_iam_policy_attachment" "s3_attach" {
  name       = "${var.environment}-s3-attach"
  roles      = [aws_iam_role.ec2_s3_role.name]
  policy_arn = aws_iam_policy.s3_access.arn
}

# Instance profile (so EC2 can use the role)
resource "aws_iam_instance_profile" "ec2_s3_profile" {
  name = "${var.environment}-ec2-s3-profile"
  role = aws_iam_role.ec2_s3_role.name
}

resource "aws_launch_template" "web_asg" {
  name_prefix   = "${var.environment}-web-lt-"
  image_id      = var.ami_id   # Later we'll replace with custom Packer AMI
  instance_type = var.instance_type
  key_name      = aws_key_pair.assignment_key.key_name

  vpc_security_group_ids = [module.security.web_sg_id]

 user_data = base64encode(<<-EOF
#!/bin/bash
# Install nginx from Amazon Linux Extras
sudo amazon-linux-extras install -y nginx1

# Install EPEL (Extra Packages for Enterprise Linux)
sudo amazon-linux-extras install -y epel
# Now stress-ng is available
sudo yum install -y stress-ng

# Start and enable nginx
sudo systemctl start nginx
sudo systemctl enable nginx

# Write a custom homepage showing the instance ID
INSTANCE_ID=$(curl -s http://169.254.169.254/latest/meta-data/instance-id)
echo "<h1>ASG Instance: $INSTANCE_ID</h1>" | sudo tee /usr/share/nginx/html/index.html
EOF
)

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name        = "${var.environment}-asg-instance"
      Environment = var.environment
    }
  }
}

resource "aws_autoscaling_group" "web_asg" {
  name               = "${var.environment}-web-asg"
  vpc_zone_identifier = module.vpc.public_subnet_ids
  min_size           = 1
  max_size           = 3
  desired_capacity = var.asg_desired_capacity

  launch_template {
    id      = aws_launch_template.web_asg.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.environment}-asg-instance"
    propagate_at_launch = true
  }

  # Required for attaching to ALB later
  health_check_type         = "EC2"
  health_check_grace_period = 300
}


# Scale-out policy (+1 instance)
resource "aws_autoscaling_policy" "scale_out" {
  name                   = "${var.environment}-scale-out"
  scaling_adjustment     = 1
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 120
  autoscaling_group_name = aws_autoscaling_group.web_asg.name
}

# CloudWatch alarm for high CPU (>=60% for 2 periods of 60s)
resource "aws_cloudwatch_metric_alarm" "high_cpu" {
  alarm_name          = "${var.environment}-high-cpu"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = 60
  alarm_description   = "Trigger scale-out when CPU >= 60%"
  alarm_actions       = [aws_autoscaling_policy.scale_out.arn]

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.web_asg.name
  }
}

# Scale-in policy (-1 instance)
resource "aws_autoscaling_policy" "scale_in" {
  name                   = "${var.environment}-scale-in"
  scaling_adjustment     = -1
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 120
  autoscaling_group_name = aws_autoscaling_group.web_asg.name
}

# CloudWatch alarm for low CPU (<=20% for 2 periods)
resource "aws_cloudwatch_metric_alarm" "low_cpu" {
  alarm_name          = "${var.environment}-low-cpu"
  comparison_operator = "LessThanOrEqualToThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = 20
  alarm_description   = "Trigger scale-in when CPU <= 20%"
  alarm_actions       = [aws_autoscaling_policy.scale_in.arn]

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.web_asg.name
  }
}



# Application Load Balancer
resource "aws_lb" "web_alb" {
  name               = "${var.environment}-web-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [module.security.alb_sg_id]
  subnets            = module.vpc.public_subnet_ids

  tags = { Name = "${var.environment}-alb" }
}

# Target Group
resource "aws_lb_target_group" "web_tg" {
  name     = "${var.environment}-web-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = module.vpc.vpc_id

  health_check {
    enabled             = true
    healthy_threshold   = 2
    unhealthy_threshold = 3
    interval            = 30
    path                = "/"
    port                = "traffic-port"
    protocol            = "HTTP"
    timeout             = 5
  }

  tags = { Name = "${var.environment}-tg" }
}

# Listener on port 80
resource "aws_lb_listener" "web_listener" {
  load_balancer_arn = aws_lb.web_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web_tg.arn
  }
}

# Attach ASG to target group
resource "aws_autoscaling_attachment" "asg_attach" {
  autoscaling_group_name = aws_autoscaling_group.web_asg.name
  lb_target_group_arn    = aws_lb_target_group.web_tg.arn
  
}