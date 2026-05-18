locals {
  aws_config_env = yamldecode(file("../config/config.yaml"))
  tags = {
    terraform = "yes"
    github    = "no"
  }
  name_of_DXGW           = "myDXG"
  listener_port          = "22"
  target_port            = "22"
  heathcheck_target_port = "22"
  target_address         = "10.0.0.1"
  domain = "mplexia.com"
}

