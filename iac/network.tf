# REQ-001 / T-004 — NAT network; dnsmasq serves *.<domain> -> Gateway IP and a fixed lease for the node.
locals {
  prefix     = tonumber(split("/", var.network_cidr)[1])
  router_ip  = cidrhost(var.network_cidr, 1)
  node_ip    = cidrhost(var.network_cidr, var.node_host_index)
  gateway_ip = cidrhost(var.network_cidr, var.gateway_host_index)
}

resource "libvirt_network" "this" {
  name      = var.name
  autostart = true

  forward = {
    mode = "nat"
  }

  domain = {
    name       = var.domain
    local_only = "yes"
  }

  dnsmasq_options = {
    option = [{ value = "address=/${var.domain}/${local.gateway_ip}" }]
  }

  ips = [{
    address = local.router_ip
    prefix  = local.prefix
    dhcp = {
      ranges = [{
        start = cidrhost(var.network_cidr, 100)
        end   = cidrhost(var.network_cidr, 199)
      }]
      hosts = [{
        mac  = var.node_mac
        ip   = local.node_ip
        name = "${var.name}-node"
      }]
    }
  }]
}
