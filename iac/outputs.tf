output "node_ip" {
  description = "Fixed IP of the Talos node (input for T-005)."
  value       = local.node_ip
}

output "gateway_ip" {
  description = "IP every *.<domain> name resolves to; must be the Cilium LB IPAM address of the Gateway (T-009)."
  value       = local.gateway_ip
}

output "dns_server" {
  description = "libvirt dnsmasq address for host split DNS (T-008)."
  value       = local.router_ip
}

output "domain" {
  value = var.domain
}

output "talos_schematic_id" {
  value = talos_image_factory_schematic.this.id
}

output "talos_installer_image" {
  description = "Installer image matching the schematic (used by the Talos machine config, T-005)."
  value       = data.talos_image_factory_urls.this.urls.installer
}

output "gpu_enabled" {
  value = local.gpu_enabled
}

output "kubeconfig_path" {
  value = local_sensitive_file.kubeconfig.filename
}

output "talosconfig_path" {
  value = local_sensitive_file.talosconfig.filename
}

output "kubernetes_version" {
  description = "Kubernetes version (talosctl upgrade-k8s target in mise run up)."
  value       = var.kubernetes_version
}
