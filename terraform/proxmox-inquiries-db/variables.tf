variable "pve_endpoint" {
  description = "Proxmox API URL, e.g. https://pve.local:8006/"
  type        = string
}

variable "pve_node" {
  description = "Proxmox node name to create the container on"
  type        = string
}

variable "pve_api_token" {
  description = "Proxmox API token in the form user@realm!tokenid=secret"
  type        = string
  sensitive   = true
}

variable "vm_id" {
  description = "Proxmox container ID; null lets Proxmox assign the next free one"
  type        = number
  default     = null
  nullable    = true
}

variable "root_password" {
  description = "Root password for the container"
  type        = string
  sensitive   = true
}

variable "ssh_public_key_path" {
  description = "Path to the public key installed for root (~ is expanded)"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "ipv4_address" {
  description = "Static IPv4 address in CIDR form, e.g. 192.168.1.50/24"
  type        = string
}

variable "ipv4_gateway" {
  description = "IPv4 default gateway"
  type        = string
}

variable "dns_servers" {
  description = "DNS servers for the container"
  type        = list(string)
}

variable "ansible_inventory_path" {
  description = "Where to write the Ansible inventory for this container"
  type        = string
  default     = "../../ansible/inquiries-db/inventory.ini"
}

variable "hostname" {
  type    = string
  default = "inquiries-db"
}

variable "cores" {
  type    = number
  default = 2
}

variable "memory_mb" {
  description = "PostgreSQL + NocoDB (Node.js in Docker) are comfortable in 2 GB"
  type        = number
  default     = 2048
}

variable "disk_gb" {
  type    = number
  default = 16
}

variable "template_file_id" {
  description = "LXC template, e.g. local:vztmpl/ubuntu-26.04-standard_26.04-1_amd64.tar.zst"
  type        = string
  default     = "local:vztmpl/ubuntu-26.04-standard_26.04-1_amd64.tar.zst"
}

variable "datastore_id" {
  description = "Proxmox storage for the root disk"
  type        = string
  default     = "local-lvm"
}

variable "bridge" {
  description = "Proxmox network bridge"
  type        = string
  default     = "vmbr0"
}
