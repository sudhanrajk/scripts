#!/bin/bash

read -p "Enter VPC name:" vpc_temp

VPC_ID=$(aws ec2 describe-vpcs \
  --filters "Name=tag:Name,Values=$vpc_temp" \
  --query "Vpcs[0].VpcId" \
  --output text)

if [ "$VPC_ID" == "None" ]; then
  echo "❌ No VPC found with Name=$vpc_temp"
  exit 1
fi

echo "Deleting all resources in VPC: $VPC_ID"

# Terminate EC2 instances
INSTANCE_IDS=$(aws ec2 describe-instances --filters "Name=vpc-id,Values=$VPC_ID" --query "Reservations[].Instances[].InstanceId" --output text)
if [ -n "$INSTANCE_IDS" ]; then
  aws ec2 terminate-instances --instance-ids $INSTANCE_IDS
  INSTANCE_NAME=$(aws ec2 describe-instances \
  --instance-ids "$INSTANCE_IDS" \
  --query "Reservations[0].Instances[0].Tags[?Key=='Name'].Value | [0]" \
  --output text)
  aws ec2 wait instance-terminated --instance-ids $INSTANCE_IDS && echo "Instance: $INSTANCE_NAME Terminated"
fi

# Delete load balancers
LB_ARN=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$VPC_ID'].LoadBalancerArn" --output text)
if [ -n "$LB_ARN" ]; then

  LISTENER_ARN=$(aws elbv2 describe-listeners --load-balancer-arn $LB_ARN --query "Listeners[].ListenerArn" --output text)
  if [ -n "$LISTENER_ARN" ]; then
    aws elbv2 delete-listener --listener-arn $LISTENER_ARN
  fi

   ALB_Name=$(aws elbv2 describe-load-balancers \
    --load-balancer-arns "$LB_ARN" \
    --query "LoadBalancers[0].LoadBalancerName" \
    --output text)

  aws elbv2 delete-load-balancer --load-balancer-arn $LB_ARN
  aws elbv2 wait load-balancers-deleted --load-balancer-arns $LB_ARN &&   echo "Load Balancer: $ALB_Name Deleted"
fi

# Delete Target Groups
TG_ARN=$(aws elbv2 describe-target-groups --query "TargetGroups[?VpcId=='$VPC_ID'].TargetGroupArn" --output text)
if [ -n "$TG_ARN" ]; then
 TG_NAME=$(aws elbv2 describe-target-groups \
  --target-group-arns "$TG_ARN" \
  --query "TargetGroups[0].TargetGroupName" \
  --output text)
 aws elbv2 delete-target-group --target-group-arn $TG_ARN && echo "Target Group: $TG_NAME Deleted"
fi

# Store EIP allocation IDs attached to NAT Gateways in the VPC
echo "Fetching EIPs allocated to NAT Gateway"
EIP_ALLOC_IDS=$(aws ec2 describe-nat-gateways \
  --filter "Name=vpc-id,Values=$VPC_ID" \
  --query "NatGateways[].NatGatewayAddresses[].AllocationId" \
  --output text)

# Delete NAT Gateway
NAT_GW_ID=$(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$VPC_ID" --query "NatGateways[].NatGatewayId" --output text)
for NAT_GW_ID in $NAT_GW_ID; do
  aws ec2 delete-nat-gateway --nat-gateway-id $NAT_GW_ID
done
  aws ec2 wait nat-gateway-deleted --nat-gateway-ids $NAT_GW_ID && echo "NAT Gateway: $NAT_GW_ID Deleted"

# Release EIP
for EIP_ID in $EIP_ALLOC_ID; do
  aws ec2 release-address --allocation-id "$EIP_ID" && echo "Released Elastic IP: $EIP_ID"
done

# Detach and delete Internet Gateway
IGW_ID=$(aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$VPC_ID" --query "InternetGateways[].InternetGatewayId" --output text)
if [ -n "$IGW_ID" ]; then
  echo "Detaching IGW: $IGW_ID"
  aws ec2 detach-internet-gateway --internet-gateway-id $IGW_ID --vpc-id $VPC_ID
  aws ec2 delete-internet-gateway --internet-gateway-id $IGW_ID
fi

# Disassociate and delete route tables
RTB_IDS=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$VPC_ID" --query "RouteTables[].RouteTableId" --output text)
for RTB_ID in $RTB_IDS; do

   # Check if it's the main route table
   IS_MAIN=$(aws ec2 describe-route-tables \
   --route-table-ids "$RTB_ID" \
   --query 'RouteTables[].Associations[?Main==`true`]' \
   --output text)

  if [ -n "$IS_MAIN" ]; then
    echo "🛑 Skipping main/default route table: $RTB_ID"
    continue
  fi
  ASSOC_IDS=$(aws ec2 describe-route-tables --route-table-ids $RTB_ID \
  --query 'RouteTables[].Associations[?Main==`false`].RouteTableAssociationId' --output text)
  for ASSOC_ID in $ASSOC_IDS; do
    aws ec2 disassociate-route-table --association-id $ASSOC_ID
  done
  aws ec2 delete-route-table --route-table-id $RTB_ID && echo "Route table: $RTB_ID Deleted"
done

# Delete subnets
SUBNET_IDS=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" --query "Subnets[].SubnetId" --output text)
for SUBNET_ID in $SUBNET_IDS; do
  aws ec2 delete-subnet --subnet-id $SUBNET_ID && echo "Subnet: $SUBNET_ID DELETED"
done

# Delete Security Groups (except default)
SG_IDS=$(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC_ID" --query "SecurityGroups[?GroupName!='default'].GroupId" --output text)
for SG_ID in $SG_IDS; do
  aws ec2 delete-security-group --group-id $SG_ID && echo "Deleting Security Group: $SG_ID"
done

# Finally delete the VPC
echo "Deleting VPC: $VPC_ID"
aws ec2 delete-vpc --vpc-id $VPC_ID && echo "✅ VPC $VPC_ID deleted successfully."
