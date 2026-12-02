terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.117"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "proxmox" {
  endpoint  = var.pve_endpoint
  api_token = var.pve_api_token
  insecure  = true # self-signed cert on a homelab host
}

resource "proxmox_virtual_environment_container" "caddy" {
  node_name     = var.pve_node
  vm_id         = var.vm_id
  unprivileged  = true
  start_on_boot = true
  started       = true
  protection    = true # blocks accidental deletion; set false before a destroy
  tags          = ["caddy", "terraform"]

  # Boot the reverse proxy before the services behind it
  startup {
    order    = 1
    up_delay = 5
  }

  operating_system {
    template_file_id = var.template_file_id
    type             = "ubuntu"
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 512
    swap      = 0
  }

  disk {
    datastore_id = var.datastore_id
    size         = 4
  }

  network_interface {
    name   = "eth0"
    bridge = var.bridge
  }

  initialization {
    hostname = var.hostname

    ip_config {
      ipv4 {
        address = var.ipv4_address # CIDR, e.g. 192.168.1.50/24
        gateway = var.ipv4_gateway
      }
    }

    dns {
      servers = var.dns_servers
    }

    user_account {
      keys     = [trimspace(file(pathexpand(var.ssh_public_key_path)))]
      password = var.root_password
    }
  }

  # Required for recent systemd (Ubuntu 26.04) in unprivileged containers
  features {
    nesting = true
  }
}

locals {
  caddy_ip = split("/", var.ipv4_address)[0]
}

output "caddy_ip" {
  value = local.caddy_ip
}

output "vm_id" {
  value = proxmox_virtual_environment_container.caddy.vm_id
}

# Keeps the Ansible inventory in step with the address set above
resource "local_file" "ansible_inventory" {
  filename        = var.ansible_inventory_path
  file_permission = "0644"
  content         = <<-EOT
    # Home front door. The Azure config adds its own [caddy_azure] group the same way.
    [caddy_home]
    ${local.caddy_ip} ansible_user=root

    [caddy:children]
    caddy_home
  EOT
}
