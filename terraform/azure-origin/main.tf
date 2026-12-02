terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

# Auth: run `az login` first. The subscription comes from tfvars.
provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

# Auth: export CLOUDFLARE_API_TOKEN=... (same DNS-edit token Caddy uses)
provider "cloudflare" {}

# ---- Cloudflare's published IP ranges: the only sources allowed to reach the web ports ----

data "http" "cloudflare_ipv4" {
  url = "https://www.cloudflare.com/ips-v4"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && length(compact(split("\n", self.response_body))) > 5
      error_message = "Could not fetch Cloudflare's IPv4 ranges; refusing to build firewall rules from an empty list."
    }
  }
}

locals {
  cloudflare_ipv4 = compact([for l in split("\n", data.http.cloudflare_ipv4.response_body) : trimspace(l)])
}

# ---- Azure origin ----

resource "azurerm_resource_group" "caddy" {
  name     = var.resource_group_name
  location = var.location
  tags     = var.tags
}

# ---- Own subnet in the existing VNet, with a route back to home through the tunnel ----
# Azure drops replies to 10.x addresses outside the VNet unless a route says where they go.
# Only this new subnet gets the route; the tunnel VM's subnet is left alone.

resource "azurerm_subnet" "caddy" {
  name                 = var.caddy_subnet_name
  resource_group_name  = var.vnet_resource_group
  virtual_network_name = var.vnet_name
  address_prefixes     = [var.caddy_subnet_prefix]
}

resource "azurerm_route_table" "caddy" {
  name                = "rt-${var.vm_name}"
  location            = azurerm_resource_group.caddy.location
  resource_group_name = azurerm_resource_group.caddy.name
  tags                = var.tags

  dynamic "route" {
    for_each = var.home_network_cidrs
    content {
      name                   = "to-home-${replace(replace(route.value, ".", "-"), "/", "_")}"
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = var.vpn_gateway_ip
    }
  }
}

resource "azurerm_subnet_route_table_association" "caddy" {
  subnet_id      = azurerm_subnet.caddy.id
  route_table_id = azurerm_route_table.caddy.id
}

resource "azurerm_public_ip" "caddy" {
  name                = "pip-${var.vm_name}"
  location            = azurerm_resource_group.caddy.location
  resource_group_name = azurerm_resource_group.caddy.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_network_security_group" "caddy" {
  name                = "nsg-${var.vm_name}"
  location            = azurerm_resource_group.caddy.location
  resource_group_name = azurerm_resource_group.caddy.name
  tags                = var.tags

  # Public web traffic only via Cloudflare
  security_rule {
    name                       = "allow-web-from-cloudflare"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["80", "443"]
    source_address_prefixes    = local.cloudflare_ipv4
    destination_address_prefix = "*"
  }

  # SSH (for Ansible) and direct web testing, only from across the OpenVPN tunnel
  security_rule {
    name                       = "allow-admin-from-vpn"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "80", "443"]
    source_address_prefixes    = var.admin_source_cidrs
    destination_address_prefix = "*"
  }

  # Azure's default rules allow anything from inside the VNet; this closes that
  security_rule {
    name                       = "deny-all-other-inbound"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_interface" "caddy" {
  name                = "nic-${var.vm_name}"
  location            = azurerm_resource_group.caddy.location
  resource_group_name = azurerm_resource_group.caddy.name
  tags                = var.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.caddy.id
    private_ip_address_allocation = var.private_ip == null ? "Dynamic" : "Static"
    private_ip_address            = var.private_ip
    public_ip_address_id          = azurerm_public_ip.caddy.id
  }
}

resource "azurerm_network_interface_security_group_association" "caddy" {
  network_interface_id      = azurerm_network_interface.caddy.id
  network_security_group_id = azurerm_network_security_group.caddy.id
}

resource "azurerm_linux_virtual_machine" "caddy" {
  name                            = var.vm_name
  computer_name                   = var.vm_name
  location                        = azurerm_resource_group.caddy.location
  resource_group_name             = azurerm_resource_group.caddy.name
  size                            = var.vm_size
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.caddy.id]
  tags                            = var.tags

  admin_ssh_key {
    username   = var.admin_username
    public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = 30
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = var.image_offer
    sku       = var.image_sku
    version   = "latest"
  }

  # Firewall and return route in place before the VM boots
  depends_on = [
    azurerm_network_interface_security_group_association.caddy,
    azurerm_subnet_route_table_association.caddy,
  ]
}

# ---- Cloudflare: second proxied A record next to home's ----
# Off until Caddy on the VM is serving; then set publish_dns = true and apply again.
# The comment marks it as Azure's so the home DDNS updater never touches it.

resource "cloudflare_dns_record" "azure" {
  count   = var.publish_dns ? 1 : 0
  zone_id = var.cloudflare_zone_id
  name    = var.site_domain
  type    = "A"
  content = azurerm_public_ip.caddy.ip_address
  proxied = true
  ttl     = 1 # automatic (required for proxied records)
  comment = var.dns_comment
}

# ---- Ansible inventory: adds this VM to the [caddy] group alongside home ----

resource "local_file" "ansible_inventory" {
  filename        = var.ansible_inventory_path
  file_permission = "0644"
  content         = <<-EOT
    # Azure front door, written by terraform/azure-origin
    [caddy_azure]
    ${azurerm_network_interface.caddy.private_ip_address} ansible_user=${var.admin_username}

    [caddy:children]
    caddy_azure
  EOT
}

output "public_ip" {
  description = "Goes into Cloudflare as the second A record"
  value       = azurerm_public_ip.caddy.ip_address
}

output "private_ip" {
  description = "Reached over the OpenVPN tunnel for SSH/Ansible"
  value       = azurerm_network_interface.caddy.private_ip_address
}
