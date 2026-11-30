# REQ-001 / T-004 — NAT network; dnsmasq resolves *.<domain> to the Gateway IP and gives the node a fixed lease.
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

  # No `domain` block: it would hand out var.domain as the DHCP search domain,
  # and with the wildcard below every external name would resolve to the Gateway.
  dnsmasq_options = {
    option = [
      { value = "address=/${var.domain}/${local.gateway_ip}" },
      # Answer every query for the domain here: AAAA gets an empty answer instead of being
      # forwarded upstream, where it times out.
      { value = "local=/${var.domain}/" },
    ]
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
