#!/bin/bash

# Create VPC

read -p "Enter VPC Name: " VPC_Name

VPC_ID=$(aws ec2 create-vpc \
  --cidr-block 10.0.0.0/16 \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=$VPC_Name}]" \
  --query 'Vpc.VpcId' --output text) && echo "Created VPC: $VPC_Name"

# Create Public Subnets

PUBLIC_SUBNET1_ID=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.0.0/24 \
  --availability-zone ap-south-1a \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=My_PublicSn1}]' \
  --query 'Subnet.SubnetId' --output text) && echo "Created Public Subnet 1: $PUBLIC_SUBNET1_ID"

PUBLIC_SUBNET2_ID=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.1.0/24 \
  --availability-zone ap-south-1b \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=My_PublicSn2}]' \
  --query 'Subnet.SubnetId' --output text) && echo "Created Public Subnet 2: $PUBLIC_SUBNET2_ID"

# Create Private Subnet

PRIVATE_SUBNET_ID=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.2.0/24 \
  --availability-zone ap-south-1a \
  --tag-specifications 'ResourceType=subnet,Tags=[{Key=Name,Value=My_PrivateSn}]' \
  --query 'Subnet.SubnetId' --output text) && echo "Created Private Subnet: $PRIVATE_SUBNET_ID"

# Create Internet Gateway and attach to VPC

IGW_ID=$(aws ec2 create-internet-gateway \
  --tag-specifications 'ResourceType=internet-gateway,Tags=[{Key=Name,Value=MyIGW}]' \
  --query 'InternetGateway.InternetGatewayId' --output text) && echo "Created IGW: $IGW_ID"

aws ec2 attach-internet-gateway --internet-gateway-id $IGW_ID --vpc-id $VPC_ID && echo "Attached IGW $IGW_ID to VPC $VPC_ID"

# Create and configure public route table

PUBLIC_ROUTE_TABLE_ID=$(aws ec2 create-route-table \
  --vpc-id $VPC_ID \
  --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=PublicRT}]' \
  --query 'RouteTable.RouteTableId' --output text) && echo "Created Public Route Table: $PUBLIC_ROUTE_TABLE_ID"

aws ec2 create-route --route-table-id $PUBLIC_ROUTE_TABLE_ID \
  --destination-cidr-block 0.0.0.0/0 --gateway-id $IGW_ID  && echo "Added route to IGW in public route table"

aws ec2 associate-route-table --route-table-id $PUBLIC_ROUTE_TABLE_ID --subnet-id $PUBLIC_SUBNET1_ID
aws ec2 associate-route-table --route-table-id $PUBLIC_ROUTE_TABLE_ID --subnet-id $PUBLIC_SUBNET2_ID
echo "Associated public route table with public subnets"

aws ec2 modify-subnet-attribute --subnet-id $PUBLIC_SUBNET1_ID --map-public-ip-on-launch
aws ec2 modify-subnet-attribute --subnet-id $PUBLIC_SUBNET2_ID --map-public-ip-on-launch
echo "Enabled auto-assign public IPs on public subnets"


# Allocate Elastic IP for NAT Gateway

EIP_ALLOC_ID=$(aws ec2 allocate-address --domain vpc --query 'AllocationId' --output text) && echo "Allocated Elastic IP: $EIP_ALLOC_ID"

# Create NAT Gateway in public subnet

NAT_GW_ID=$(aws ec2 create-nat-gateway \
  --subnet-id $PUBLIC_SUBNET1_ID \
  --allocation-id $EIP_ALLOC_ID \
  --tag-specifications 'ResourceType=natgateway,Tags=[{Key=Name,Value=MyNAT}]' \
  --query 'NatGateway.NatGatewayId' --output text) && echo "Created NAT Gateway: $NAT_GW_ID"

# Wait for NAT Gateway to become available

aws ec2 wait nat-gateway-available --nat-gateway-ids $NAT_GW_ID && echo "NAT Gateway is now available"

# Create and configure private route table

PRIVATE_ROUTE_TABLE_ID=$(aws ec2 create-route-table \
  --vpc-id $VPC_ID \
  --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=PrivateRT}]' \
  --query 'RouteTable.RouteTableId' --output text) && echo "Created Private Route Table: $PRIVATE_ROUTE_TABLE_ID"

aws ec2 create-route --route-table-id $PRIVATE_ROUTE_TABLE_ID \
  --destination-cidr-block 0.0.0.0/0 --nat-gateway-id $NAT_GW_ID

aws ec2 associate-route-table --route-table-id $PRIVATE_ROUTE_TABLE_ID --subnet-id $PRIVATE_SUBNET_ID
echo "Configured private route table with NAT Gateway"


# Create Public SG

PUBLIC_SG_ID=$(aws ec2 create-security-group \
  --group-name PublicSG \
  --description "Public Security Group" \
  --vpc-id $VPC_ID \
  --tag-specifications 'ResourceType=security-group,Tags=[{Key=Name,Value=PublicSG}]' \
  --query 'GroupId' --output text) && echo "Created Public Security Group: $PUBLIC_SG_ID"

MY_IP=$(curl -s ifconfig.me)/32
aws ec2 authorize-security-group-ingress --group-id $PUBLIC_SG_ID --protocol tcp --port 22 --cidr $MY_IP
aws ec2 authorize-security-group-ingress --group-id $PUBLIC_SG_ID --protocol tcp --port 80 --cidr 0.0.0.0/0
echo "Added SSH and HTTP ingress rules to Public SG"


# Create Private SG (only allow internal VPC traffic)

PRIVATE_SG_ID=$(aws ec2 create-security-group \
  --group-name PrivateSG \
  --description "Private Security Group" \
  --vpc-id $VPC_ID \
  --tag-specifications 'ResourceType=security-group,Tags=[{Key=Name,Value=PrivateSG}]' \
  --query 'GroupId' --output text) && echo "Created Private Security Group: $PRIVATE_SG_ID"

aws ec2 authorize-security-group-ingress --group-id $PRIVATE_SG_ID --protocol -1 --cidr 10.0.0.0/16
echo "Allowed internal VPC traffic to Private SG"


# Create ALB SG

SG_ALB_ID=$(aws ec2 create-security-group \
  --group-name ALBSG \
  --description "ALB Security Group" \
  --vpc-id $VPC_ID \
  --tag-specifications 'ResourceType=security-group,Tags=[{Key=Name,Value=ALBSG}]' \
  --query 'GroupId' --output text) && echo "Created ALB Security Group: $SG_ALB_ID"

aws ec2 authorize-security-group-ingress --group-id $SG_ALB_ID --protocol tcp --port 80 --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id $SG_ALB_ID --protocol tcp --port 443 --cidr 0.0.0.0/0
echo "Added HTTP and HTTPS ingress rules to ALB SG"


# Get latest Ubuntu AMI (Free Tier eligible)

UBUNTU_AMI_ID=$(aws ec2 describe-images \
  --owners 099720109477 \
  --filters 'Name=name,Values=ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*' 'Name=state,Values=available' \
  --query 'Images | sort_by(@, &CreationDate) | [-1].ImageId' \
  --output text) && echo "Using Ubuntu AMI: $UBUNTU_AMI_ID"


# Launch Ubuntu EC2 instance in private subnet

read -p "Enter Instance Name:" InstanceName

PRIVATE_INSTANCE_ID=$(aws ec2 run-instances \
  --image-id $UBUNTU_AMI_ID \
  --count 1 \
  --instance-type t2.micro \
  --key-name RSA_DevOps \
  --subnet-id $PRIVATE_SUBNET_ID \
  --security-group-ids $PRIVATE_SG_ID \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$InstanceName}]" \
  --query 'Instances[0].InstanceId' \
  --output text)
echo "Launched private Ubuntu EC2 instance: $PRIVATE_INSTANCE_ID"

# Wait for Instance to launch:

aws ec2 wait instance-running --instance-ids $PRIVATE_INSTANCE_ID && echo "Attached IAM Role 'SSMRole' to instance $InstanceName"

# Attach IAM Role (SSMRole)

aws ec2 associate-iam-instance-profile \
  --instance-id $PRIVATE_INSTANCE_ID \
  --iam-instance-profile Name=SSMRole

# Wait for Instance to launch:

aws ec2 wait instance-running --instance-ids $PRIVATE_INSTANCE_ID && echo "Private instance is now running. Proceeding with Target Group registration."

# Create Target Group for HTTP traffic (port 80)

TARGET_GROUP_ARN=$(aws elbv2 create-target-group \
  --name PrivateTG \
  --protocol HTTP \
  --port 80 \
  --vpc-id $VPC_ID \
  --target-type instance \
  --health-check-protocol HTTP \
  --health-check-path / \
  --query 'TargetGroups[0].TargetGroupArn' --output text) && echo "Created Target Group: PrivateTG"

# Register private EC2 instance to target group

aws elbv2 register-targets \
  --target-group-arn $TARGET_GROUP_ARN \
  --targets Id=$PRIVATE_INSTANCE_ID && echo "Registered Private Instance $InstanceName to Target Group"

# Create ALB across 2 public subnets

ALB_ARN=$(aws elbv2 create-load-balancer \
  --name MyALB \
  --subnets $PUBLIC_SUBNET1_ID $PUBLIC_SUBNET2_ID \
  --security-groups $SG_ALB_ID \
  --scheme internet-facing \
  --type application \
  --ip-address-type ipv4 \
  --query 'LoadBalancers[0].LoadBalancerArn' --output text) && echo "Load Balancer MyALB Created"

# Create Listener on port 80 that forwards to the target group

aws elbv2 create-listener \
  --load-balancer-arn $ALB_ARN \
  --protocol HTTP \
  --port 80 \
  --default-actions Type=forward,TargetGroupArn=$TARGET_GROUP_ARN && echo "Created HTTP Listener on ALB and forwarded to Target Group"
