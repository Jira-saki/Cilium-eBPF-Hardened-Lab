
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.30+-326CE5?logo=kubernetes&logoColor=white)
![Cilium](https://img.shields.io/badge/Cilium-eBPF%20Native-yellow?logo=cilium)
![Falco](https://img.shields.io/badge/Falco-modern__bpf-00AEC7?logo=falco)
![Terraform](https://img.shields.io/badge/IaC-Terraform%20Libvirt-7B42BC?logo=terraform)
![Kernel](https://img.shields.io/badge/Linux%20Kernel-6.8+-blue?logo=linux)
![Certification Focus](https://img.shields.io/badge/Exam%20Target-CKS%20Prep-success)

An enterprise-grade, eBPF-native Kubernetes runtime security and observability testbed provisioned locally on KVM (Ubuntu 24.04, Linux Kernel 6.8) using Terraform and Cloud-Init.

---

## Architecture Highlights

This platform eliminates legacy `iptables` and `kube-proxy` entirely, shifting service routing, ingress proxying, network policy enforcement, and runtime thread detection directly into the Linux Kernel using **eBPF (Extended Berkeley Packet Filter)**.

```text
+-------------------------------------------------------------------------------+
|                             Kubernetes Nodes (KVM)                            |
|                                                                               |
|   +-----------------------+                    +--------------------------+   |
|   |      User Space       |                    |        User Space        |   |
|   |  - Hubble UI (L7 Map) |                    |  - Falco Threat Engine   |   |
|   |  - Cilium Ingress     |                    |    (Alerting & Analysis) |   |
|   +-----------^-----------+                    +------------^-------------+   |
|               |                                             |                 |
|   ════════════╪═════════════════════════════════════════════╪══════════════   |
|               | (eBPF Maps / Ring Buffer)                   | (Syscall Probe) |
|   +-----------v---------------------------------------------v-------------+   |
|   |                       Linux Kernel Space (eBPF)                       |   |
|   |                                                                       |   |
|   |   [ Cilium eBPF Data Plane ]              [ Falco modern_bpf ]        |   |
|   |   - Replacement for kube-proxy            - Kernel syscall auditing   |   |
|   |   - XDP / Socket-level load balancing     - Container breakout guard  |   |
|   |   - L3/L4/L7 Network Observability        - Sensitive file monitoring |   |
+-------------------------------------------------------------------------------+
Core Technology StackVirtualization Layer: KVM / QEMU managed via dmacvicar/libvirt Terraform Provider.OS Provisioning: Ubuntu 24.04 LTS (Cloud Image) configured via Cloud-Init.Control Plane Bootstrap: kubeadm v1.30+ executed with --skip-phases=addon/kube-proxy.CNI & L7 Ingress: Cilium in full kubeProxyReplacement=true mode with built-in Envoy-based Ingress Controller and L2 Announcements.Observability: Cilium Hubble Relay & Hubble UI for real-time L3–L7 packet inspection and dependency graph mapping.Runtime Threat Detection: Falco deployed with driver.kind=modern_bpf leveraging kernel BTF (BPF Type Format).Topology & Network AllocationNode NameRoleIP AddressvCPURAMDiskcks-controlplaneControl Plane192.168.150.1048 GB40 GBcks-worker01Worker / Ingress192.168.150.21416 GB40 GBcks-worker02Worker / Workloads192.168.150.22416 GB40 GBHost Machine: ThinkPad Workstation (64 GB RAM, Ubuntu Host)Pod CIDR: 10.244.0.0/16Virtual Bridge: virbr0 (192.168.150.0/24)Deployment StagesInfrastructure Provisioning:Bashcd terraform/environments/local-hob
terraform init && terraform apply -auto-approve
Kubeadm Initialization (No kube-proxy):Bashsudo kubeadm init \
  --apiserver-advertise-address=192.168.150.10 \
  --pod-network-cidr=10.244.0.0/16 \
  --skip-phases=addon/kube-proxy
Cilium eBPF Data Plane & Hubble:Bashhelm repo add cilium [https://helm.cilium.io/](https://helm.cilium.io/)
helm install cilium cilium/cilium --version 1.16.2 \
  --namespace kube-system \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="192.168.150.10" \
  --set k8sServicePort=6443 \
  --set ingressController.enabled=true \
  --set ingressController.loadbalancerMode=shared \
  --set l2announcements.enabled=true \
  --set hubble.relay.enabled=true \
  --set hubble.ui.enabled=true
Runtime Security with Falco (Modern BPF):Bashhelm repo add falcosecurity [https://falcosecurity.github.io/charts](https://falcosecurity.github.io/charts)
helm install falco falcosecurity/falco \
  --namespace falco --create-namespace \
  --set driver.kind=modern_bpf \
  --set tty=true
Verification & Proof of WorkCheck eBPF Status: cilium status (confirm KubeProxyReplacement: Strict/True)Verify Zero kube-proxy: kubectl get ds -n kube-system (ensure no kube-proxy daemonset exists)Hubble UI Dashboard: Port-forward svc/hubble-ui on port 12000 to visualize real-time network flow and network policy verdicts.Falco Syscall Trigger: Exec into a test pod and access /etc/shadow to verify immediate alerts in Falco container logs.