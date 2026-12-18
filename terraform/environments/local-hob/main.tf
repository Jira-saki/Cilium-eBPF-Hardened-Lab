terraform {
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "0.7.6"
    }
  }
}

provider "libvirt" {
  uri = "qemu:///system"
}

# 1. Storage Pool เฉพาะของ Cilium Lab
resource "libvirt_pool" "cilium_pool" {
  name = "cilium_pool"
  type = "dir"
  path = "/var/lib/libvirt/images/cilium-pool"
}

# 2. Base Image Volume
resource "libvirt_volume" "ubuntu_base" {
  name   = "ubuntu-noble-base.qcow2"
  pool   = libvirt_pool.cilium_pool.name
  source = "/var/lib/libvirt/images/iso/noble-server-cloudimg-amd64.img"
  format = "qcow2"
}

# 3. Isolated Network Subnet (192.168.160.0/24) - แยกขาดจาก CKS Drill
resource "libvirt_network" "cilium_net" {
  name      = "cilium-k8s-net"
  mode      = "nat"
  domain    = "cilium.local"
  addresses = ["192.168.160.0/24"]

  dhcp {
    enabled = true
  }

  dns {
    enabled = true
    hosts {
      hostname = "cilium-controlplane"
      ip       = "192.168.160.10"
    }
    hosts {
      hostname = "cilium-worker-01"
      ip       = "192.168.160.11"
    }
    hosts {
      hostname = "cilium-worker-02"
      ip       = "192.168.160.12"
    }
  }
}

# 4. Multi-Node Topology (Tuned for 64GB RAM / 12 Cores with MLOps Workloads)
locals {
  nodes = {
    "cilium-controlplane" = {
      vcpu   = 2
      memory = 8192        # 8 GB RAM
      disk   = 42949672960 # 40 GB
      mac    = "52:54:00:16:00:10"
      ip     = "192.168.160.10"
    }
    "cilium-worker-01" = {
      vcpu   = 4
      memory = 16384       # 16 GB RAM (MLOps Platform & Data Tier)
      disk   = 64424509440 # 60 GB
      mac    = "52:54:00:16:00:11"
      ip     = "192.168.160.11"
    }
    "cilium-worker-02" = {
      vcpu   = 4
      memory = 16384       # 16 GB RAM (Model Serving & Compute Workloads)
      disk   = 64424509440 # 60 GB
      mac    = "52:54:00:16:00:12"
      ip     = "192.168.160.12"
    }
  }
}

# 5. OS Disk
resource "libvirt_volume" "node_disks" {
  for_each       = local.nodes
  name           = "${each.key}-disk.qcow2"
  pool           = libvirt_pool.cilium_pool.name
  base_volume_id = libvirt_volume.ubuntu_base.id
  size           = each.value.disk
}

# 6. Cloud-Init ISO
resource "libvirt_cloudinit_disk" "node_init" {
  for_each = local.nodes
  name     = "${each.key}-init.iso"
  pool     = libvirt_pool.cilium_pool.name
  user_data = templatefile("${path.module}/../../../cloud-init/common-k8s.cfg", {
    ssh_key = fileexists(pathexpand("~/.ssh/id_ed25519.pub")) ? file(pathexpand("~/.ssh/id_ed25519.pub")) : ""
  })
}

# 7. Virtual Machine Instance
resource "libvirt_domain" "k8s_nodes" {
  for_each = local.nodes
  name     = each.key
  memory   = each.value.memory
  vcpu     = each.value.vcpu

  # Falco x86-64-v2
  cpu {
    mode = "host-passthrough"
  }
  cloudinit = libvirt_cloudinit_disk.node_init[each.key].id

  network_interface {
    network_id     = libvirt_network.cilium_net.id
    mac            = each.value.mac
    wait_for_lease = true
  }

  disk {
    volume_id = libvirt_volume.node_disks[each.key].id
  }

  console {
    type        = "pty"
    target_port = "0"
    target_type = "serial"
  }

  graphics {
    type        = "vnc"
    listen_type = "address"
  }
}