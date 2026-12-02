variable "subscription_id" {
  description = "Azure subscription ID (az account show --query id -o tsv)"
  type        = string
}

variable "location" {
  description = "Azure region; must match the VNet's region, e.g. eastus"
  type        = string
}

variable "resource_group_name" {
  description = "New resource group for the Caddy VM"
  type        = string
  default     = "rg-caddy"
}

variable "vnet_resource_group" {
  description = "Resource group of the existing VNet your OpenVPN tunnel reaches"
  type        = string
}

variable "vnet_name" {
  description = "Existing VNet your OpenVPN tunnel reaches"
  type        = string
}

variable "caddy_subnet_name" {
  description = "New subnet created in that VNet for the Caddy VM"
  type        = string
  default     = "snet-caddy"
}

variable "caddy_subnet_prefix" {
  description = "Unused range inside the VNet's address space for the new subnet"
  type        = string
  default     = "10.20.2.0/24"
}

variable "vpn_gateway_ip" {
  description = "Private IP of the VM that ends the OpenVPN tunnel in Azure (its eth0 address)"
  type        = string
}

variable "home_network_cidrs" {
  description = "Networks on the home side of the tunnel; replies to these go via vpn_gateway_ip"
  type        = list(string)
  default     = ["10.10.0.0/24", "10.99.0.0/24"]
}

variable "private_ip" {
  description = "Fixed private IP inside the subnet, or null to let Azure pick one"
  type        = string
  default     = null
}

variable "admin_source_cidrs" {
  description = "Addresses your Ansible machine's traffic arrives from over the tunnel (home LAN if routed, or the OpenVPN server/tunnel IP if NATed)"
  type        = list(string)
}

variable "vm_name" {
  type    = string
  default = "caddy-azure"
}

variable "vm_size" {
  description = "Standard_B1s (1 vCPU, 1 GiB) is plenty for a static site"
  type        = string
  default     = "Standard_B1s"
}

variable "admin_username" {
  type    = string
  default = "azureuser"
}

variable "ssh_public_key_path" {
  description = "Public key for the admin user (same one the home container uses)"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "image_offer" {
  description = "Check with: az vm image list --publisher Canonical --offer ubuntu-26_04-lts --all -o table"
  type        = string
  default     = "ubuntu-26_04-lts"
}

variable "image_sku" {
  type    = string
  default = "server"
}

variable "tags" {
  type = map(string)
  default = {
    app        = "caddy"
    managed_by = "terraform"
  }
}

# ---- Cloudflare ----

variable "cloudflare_zone_id" {
  description = "Zone ID from the zone's Overview page in Cloudflare (right-hand column)"
  type        = string
}

variable "site_domain" {
  type    = string
  default = "example.com"
}

variable "dns_comment" {
  description = "Marks the A record as Azure's; must differ from home's (caddy-home)"
  type        = string
  default     = "caddy-azure"
}

variable "publish_dns" {
  description = "Create the Cloudflare A record. Leave false until Caddy on the VM is serving."
  type        = bool
  default     = false
}

variable "ansible_inventory_path" {
  type    = string
  default = "../../ansible/caddy/inventory_azure.ini"
}
