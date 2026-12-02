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

# PostgreSQL (inquiries), NocoDB (in Docker) and cloudflared for the inquiry form.
# Nothing here is reachable from the internet: cloudflared only connects outbound.
resource "proxmox_virtual_environment_container" "inquiries_db" {
  node_name     = var.pve_node
  vm_id         = var.vm_id
  unprivileged  = true
  start_on_boot = true
  started       = true
  protection    = true # blocks accidental deletion; set false before a destroy
  tags          = ["inquiries", "postgres", "terraform"]

  startup {
    order    = 2
    up_delay = 10
  }

  operating_system {
    template_file_id = var.template_file_id
    type             = "ubuntu"
  }

  cpu {
    cores = var.cores
  }

  memory {
    dedicated = var.memory_mb
    swap      = 512
  }

  disk {
    datastore_id = var.datastore_id
    size         = var.disk_gb
  }

  network_interface {
    name   = "eth0"
    bridge = var.bridge
  }

  initialization {
    hostname = var.hostname

    ip_config {
      ipv4 {
        address = var.ipv4_address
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

  # nesting: needed by systemd on Ubuntu 26.04 and by Docker (NocoDB) in an unprivileged container
  features {
    nesting = true
  }
}

locals {
  db_ip = split("/", var.ipv4_address)[0]
}

output "vm_id" {
  description = "Container ID Proxmox assigned"
  value       = proxmox_virtual_environment_container.inquiries_db.vm_id
}

output "inquiries_db_ip" {
  value = local.db_ip
}

output "nocodb_url" {
  value = "http://${local.db_ip}:8080"
}

resource "local_file" "ansible_inventory" {
  filename        = var.ansible_inventory_path
  file_permission = "0644"
  content         = <<-EOT
    # Written by terraform/inquiries-db
    [inquiries_db]
    ${local.db_ip} ansible_user=root
  EOT
}
