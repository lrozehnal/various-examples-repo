
## Create VPC
resource "aws_vpc" "vpc" {
  provider             = aws.ap-southeast-2
  cidr_block           = local.aws_config_env.vpc.transit.cidr
  instance_tenancy     = "default"
  enable_dns_hostnames = "true"
  tags = merge(local.tags, {
    Name = local.aws_config_env.vpc.transit.name
  })
}

## Create IAM role for VPC flowlogs (1/3)
resource "aws_iam_role" "flow_logs_role" {
  provider = aws.ap-southeast-2
  name     = "vpc-flow-logs-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "vpc-flow-logs.amazonaws.com"
        }
      }
    ]
  })
  tags = merge(local.tags, {
    Name = "IAM role for VPC flowlog"
  })
}

## Create IAM policy and attach it to IAM role so the logs can be sent by VPC to CloudWatch (2/3)
resource "aws_iam_role_policy" "flow_logs_policy" {
  provider = aws.ap-southeast-2
  name     = "vpc-flow-logs-policy"
  role     = aws_iam_role.flow_logs_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Effect   = "Allow"
        Resource = "*"
      }
    ]
  })
}

## Create Cloudwatch log group for flow logs (3/3)
resource "aws_cloudwatch_log_group" "vpc_flow_logs" {
  provider         = aws.ap-southeast-2
  name = "AWS-VPC-flowlogs"
  tags = merge(local.tags, {
    Name = "Transit VPC flowlogs"
  })
}

## Create flowlog from VPC to Cloudwatch
resource "aws_flow_log" "vpc_flow_log" {
  provider         = aws.ap-southeast-2
  log_destination      = aws_cloudwatch_log_group.vpc_flow_logs.arn
  log_destination_type = "cloud-watch-logs"
  traffic_type         = "ALL"
  vpc_id            = aws_vpc.vpc.id
  
  iam_role_arn = aws_iam_role.flow_logs_role.arn
  max_aggregation_interval = 60
}

## Lookup for available availability zones in given AWS region
data "aws_availability_zones" "available" {
  provider = aws.ap-southeast-2
  state    = "available"
}

## Create a list of all (three - staticly) AZs
locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3) # First 3 AZs
}

## Create subnets in each AZ
resource "aws_subnet" "subnets" {
  provider          = aws.ap-southeast-2
  count             = length(local.azs)
  vpc_id            = aws_vpc.vpc.id
  cidr_block        = cidrsubnets(local.aws_config_env.vpc.transit.cidr, 2, 2, 2)[count.index]
  availability_zone = local.azs[count.index]

  tags = merge(local.tags, {
    Name = "${local.aws_config_env.vpc.transit.name}-${local.azs[count.index]}"
  })
}

## Create TGW
resource "aws_ec2_transit_gateway" "tgw" {
  provider        = aws.ap-southeast-2
  amazon_side_asn = "64994"
  tags = merge(local.tags, {
    Name = "TGW for transit purposes"
  })
}

## Attach the VPC to the TGW
resource "aws_ec2_transit_gateway_vpc_attachment" "vpc-attachment" {
  provider           = aws.ap-southeast-2
  transit_gateway_id = aws_ec2_transit_gateway.tgw.id
  vpc_id             = aws_vpc.vpc.id
  subnet_ids         = aws_subnet.subnets[*].id
  dns_support        = "enable"
  ipv6_support       = "disable"
  tags = merge(local.tags, {
    Name = "transit VPC attachment to TGW"
  })
}

## Create route-table within the VPC
resource "aws_route_table" "route_table" {
  provider = aws.ap-southeast-2
  vpc_id   = aws_vpc.vpc.id
  tags = merge(local.tags, {
    Name = local.aws_config_env.vpc.transit.name
  })
}

## Associate all subnets with the route-table
resource "aws_route_table_association" "route_table_subnet_association" {
  provider       = aws.ap-southeast-2
  count          = length(data.aws_availability_zones.available.zone_ids)
  subnet_id      = aws_subnet.subnets[count.index].id
  route_table_id = aws_route_table.route_table.id
}

## Setup default route within VPC route-table to TGW
resource "aws_route" "default_route" {
  provider               = aws.ap-southeast-2
  route_table_id         = aws_route_table.route_table.id
  destination_cidr_block = "0.0.0.0/0"
  transit_gateway_id     = aws_ec2_transit_gateway.tgw.id
}

## Lookup Direct Connect Gateway
data "aws_dx_gateway" "dxgw" {
  name     = local.name_of_DXGW
  provider = aws.ap-southeast-2
}

## Associate the Direct Connect Gateway with TGW
resource "aws_dx_gateway_association" "dxgw_to_tgw" {
  provider              = aws.ap-southeast-2
  dx_gateway_id         = data.aws_dx_gateway.dxgw.id
  associated_gateway_id = aws_ec2_transit_gateway.tgw.id

  allowed_prefixes = [
    "10.0.0.0/16",
    "172.16.0.0/12",
    "192.168.0.0/16",
    "0.0.0.0/0"
  ]
}

## Create Security Group for NLB
resource "aws_security_group" "SG" {
  provider          = aws.ap-southeast-2
  vpc_id   = aws_vpc.vpc.id
  tags = merge(local.tags, {
    Name = "NLB SG"
  })

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "icmp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

## Create NLB
resource "aws_lb" "nlb" {
  name               = "NLB"
  provider           = aws.ap-southeast-2
  #security_groups = [aws_security_group.SG.id]
  internal           = true
  load_balancer_type = "network"
  subnets            = aws_subnet.subnets[*].id
  ip_address_type    = "ipv4"
  tags = merge(local.tags, {
    Name = "NLB for ..."
  })
}

## Create Target group for NLB (backend)
resource "aws_lb_target_group" "tg" {
  provider    = aws.ap-southeast-2
  name        = "TG"
  port        = local.target_port
  vpc_id      = aws_vpc.vpc.id
  target_type = "ip"
  protocol    = "TCP"
  tags = merge(local.tags, {
    Name = "TG for ..."
  })
  health_check {
    protocol          = "TCP"
    port              = local.heathcheck_target_port
    healthy_threshold = 2
  }

}

## Create Listener for NLB (frontend)
resource "aws_lb_listener" "listener-tcp" {
  provider          = aws.ap-southeast-2
  load_balancer_arn = aws_lb.nlb.arn
  port              = local.listener_port
  protocol          = "TCP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.tg.arn
  }
}

## Attach target ip-address:port to target group
resource "aws_lb_target_group_attachment" "attach" {
  provider          = aws.ap-southeast-2
  target_group_arn  = aws_lb_target_group.tg.arn
  target_id         = local.target_address
  port              = local.target_port
  availability_zone = "all"
}

## Create VPC Endpoint service
resource "aws_vpc_endpoint_service" "endpointservice" {  
  provider          = aws.ap-southeast-2
  private_dns_name = "endpoint.mplexia.com"
  acceptance_required        = false
  network_load_balancer_arns = [aws_lb.nlb.arn]
  supported_regions = ["ap-southeast-2"]
  tags = merge(local.tags, {
    Name = "endpoint.mplexia.com"
  })
}

## Lookup DNS zone for private DNS name of the endpoint service
data "aws_route53_zone" "dnszone" {
  provider          = aws.ap-southeast-2
   name = local.domain
   private_zone = false
 }

## Setup verification DNS record for private DNS name of the endpoint service
resource "aws_route53_record" "verifingTXT" {
  provider          = aws.ap-southeast-2
  zone_id = data.aws_route53_zone.dnszone.id
  name =  aws_vpc_endpoint_service.endpointservice.private_dns_name_configuration[0].name
  type = "TXT"
  ttl     = "300"
  records = [ aws_vpc_endpoint_service.endpointservice.private_dns_name_configuration[0].value]
}

## Verify DNS record for private DNS name of the endpoint service
resource "aws_vpc_endpoint_service_private_dns_verification" "endpointservice_dns_verification" {
  provider          = aws.ap-southeast-2
  service_id = aws_vpc_endpoint_service.endpointservice.id
  depends_on =  [aws_route53_record.verifingTXT]
}

## Allow other AWS accounts to connect to the endpoint service
resource "aws_vpc_endpoint_service_allowed_principal" "cross_account" {
  provider = aws.ap-southeast-2
  for_each = local.aws_config_env.allowed_account
  vpc_endpoint_service_id = aws_vpc_endpoint_service.endpointservice.id
  principal_arn           = each.value.arn
}

## Configure Security group  for test EC2 instance
resource "aws_security_group" "EC2-SG" {
  provider          = aws.ap-southeast-2
  vpc_id   = aws_vpc.vpc.id
  tags = merge(local.tags, {
    Name = "EC2 SG"
  })

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "icmp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

## TEST EC2
## Lookup AMI for test EC2 Instance (1/3)
data "aws_ami" "ami" {
  provider          = aws.ap-southeast-2
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-kernel-6.*-arm64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

## Create test EC2 instance (2/3)
resource "aws_instance" "ec2" {
  provider          = aws.ap-southeast-2
  ami                         = data.aws_ami.ami.id
  instance_type               = "t4g.nano"
  subnet_id                   = aws_subnet.subnets[0].id
  vpc_security_group_ids      = [aws_security_group.EC2-SG.id]
  #key_name                    = var.key_name
  associate_public_ip_address = false
  tags = merge(local.tags, {
    Name = "Test EC2 instance"
  })
}

## Register test EC2 under the TG for testing purposes (3/3)
resource "aws_lb_target_group_attachment" "attach-ec2" {
  provider          = aws.ap-southeast-2
  target_group_arn  = aws_lb_target_group.tg.arn
  target_id         = aws_instance.ec2.private_ip
  port              = local.target_port
  # availability_zone = "all" ### I CAN'T DO "all" as the IP address of the EC2 is within the same VPC as the NLB - don't use this
}

###### THIS IS ENDPOINT  - this is expected to be within other terraform environment
## the configuration of individual lines need to match the real object within  other terraform environment

## Create SG
resource "aws_security_group" "Endpoint-SG" {
  provider          = aws.ap-southeast-2
  vpc_id   = aws_vpc.vpc.id
  tags = merge(local.tags, {
    Name = "Endpoint SG"
  })

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "icmp"
    cidr_blocks = ["0.0.0.0/0"] # Restrict!                                                                                                                                                                                                                                                                               
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

## Create endpoint
resource  "aws_vpc_endpoint" "endpoint" {
  provider          = aws.ap-southeast-2
  service_name = aws_vpc_endpoint_service.endpointservice.service_name # you won't be able to use this line, you will have to specify the name manually
  # service_name = "com.amazonaws.vpce.ap-southeast-2.vpce-svc-0xxxxxxxxxxxxxx"
  vpc_id            = aws_vpc.vpc.id
  vpc_endpoint_type = "Interface"
  subnet_ids        = aws_subnet.subnets[*].id
  private_dns_enabled = "true"
  security_group_ids = [aws_security_group.Endpoint-SG.id] 
  tags = merge(local.tags, {
    Name = "Endpoint"
  })
}



/*
## DX GW Association proposal

resource "aws_dx_gateway_association_proposal" "DXproposal" {
  provider          = aws.ap-southeast-2
  dx_gateway_id               = "888633197205"
  dx_gateway_owner_account_id = "1ebb0bb5-25b4-4686-ba65-b677a9aaccf6"
  associated_gateway_id       = aws_ec2_transit_gateway.tgw.id
}

*/

