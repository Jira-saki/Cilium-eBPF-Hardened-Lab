# Enterprise Kubernetes Security & Observability with eBPF, Cilium, and Falco

🌐 **Language:** English | [日本語](README.ja.md)

---

## 1. Project Overview & Objectives

This project builds and tests a hardened Kubernetes environment using **Extended Berkeley Packet Filter (eBPF)** on Linux. eBPF replaces the traditional network pipeline (iptables/kube-proxy), addressing performance bottlenecks, kernel-level runtime security, and deep network traffic observability.

### Key Objectives

- Deploy **Cilium CNI** powered by eBPF for kube-proxy-free service routing (eBPF Host-Routing).
- Enforce **Zero-Trust Network Architecture (ZTNA)** policies at both L3/L4 and L7 (application protocol filtering).
- Install **Hubble** for network flow observability and service dependency mapping.
- Deploy real-time, kernel-level threat detection with **Falco** (Modern eBPF engine).
- Manage the cluster remotely through secure SSH tunnels to the **Headlamp Dashboard**.

---

## 2. System Architecture & Lab Specifications

```text
[ Management Client ]
  MacBook Pro (Apple Silicon M3)
  ├── Headlamp GUI Dashboard (Port 16443 via SSH Tunnel)
  └── Hubble UI Flow Visualizer (Port 12000 via SSH Tunnel)
         │
         │  SSH Local Port Forwarding
         ▼
[ Lab Host Machine ]
  Lenovo ThinkPad (Ubuntu Server OS, Subnet: 10.47.149.0/24)
  └── KVM / Private Virtual Network (192.168.160.0/24)
         ├── Control Plane (ubuntu - 192.168.160.10) [NoSchedule Taint]
         └── Worker Node   (cilium-worker-01 - 192.168.160.11)
```

| Component | Technical Details |
| --- | --- |
| Kubernetes Version | v1.30.14 |
| Container Runtime | containerd |
| Host Environment | ThinkPad Host (10.47.149.53) / KVM Bridged Network (192.168.160.0/24) |
| Management Client | macOS (Apple Silicon M3) connected via SSH tunnels |
| Networking & Policy | Cilium v1.16+ (kube-proxy replacement, eBPF TC/XDP, Socket LB) |
| Observability | Hubble Relay & Hubble UI |
| Runtime Security | Falco (Modern eBPF driver engine) |
| Cluster Management | Headlamp Kubernetes Web/Desktop Dashboard |

---

## 3. Core Technologies & Technical Deep-Dive

### 3.1 Extended Berkeley Packet Filter (eBPF)

eBPF lets developers run sandboxed code directly inside the Linux kernel, without modifying kernel source code or loading additional kernel modules. It can efficiently hook key events such as network socket events, syscalls, tracepoints, and kprobes, with very low overhead.

### 3.2 Cilium & Identity-Based Security

Cilium abandons traditional traffic filtering based on IP addresses and ports, which change constantly in container environments, and uses **Security Identity** instead:

- **Identity Allocation:** Cilium assigns each Pod a numeric identity (metadata ID) based on its Kubernetes labels.
- **Kernel-level Enforcement:** Policies are checked in the kernel through eBPF maps, so Network Policy evaluation runs in $O(1)$, versus $O(N)$ for iptables.

### 3.3 Hubble Observability

Hubble reads flow logs directly from Cilium's eBPF maps, enabling real-time network inspection of:

- Source & destination security identity
- IP, port, and L4 protocol
- L7 data (HTTP methods, URLs, status codes, Kafka/gRPC metadata)
- Kernel packet-drop reasons (Policy Denied, Connection Dropped)

### 3.4 Falco Runtime Security

Falco is a cloud-native runtime security sensor. Using the Modern eBPF engine, it captures Linux system calls (e.g., `openat`, `execve`, `connect`) and matches them against signature rules to detect anomalies such as:

- Access to password files (`/etc/shadow`)
- Interactive shells opened inside containers
- Execution of unexpected binaries

---

## 4. Implementation, Verification & Proof of Concept

### Milestone 1: Multi-Node Architecture & Workload Isolation

- **Setup:** Configured a 2-node cluster with a taint on the control plane (`node-role.kubernetes.io/control-plane:NoSchedule`).
- **Result:** All application workloads run on `cilium-worker-01`, while the management plane on `ubuntu` oversees the cluster through the Headlamp Dashboard.

> **Figure 1:** Cluster Workload and Multi-Node Topology Map
> ![Cluster Workload and Multi-Node Topology Map](docs/00_k8s_cluster_workload_topology.png)

### Milestone 2: Kernel-level Runtime Threat Detection (Falco)

- **Test:** Simulated attack behavior on the worker node by trying to read `/etc/shadow` and write files under `/bin`.
- **Result:** The Falco Modern eBPF probe captured the system calls immediately and emitted Notice- and Error-level events to the console in real time.

> **Figure 2:** Falco Runtime Threat Detection capturing Sensitive File Access
> ![Falco Runtime Threat Detection](docs/02_falco_runtime_threat_detection.png)

### Milestone 3: Zero-Trust eBPF Network Policy (L3/L4 Enforcement)

- **Policy:** Created a `CiliumNetworkPolicy` so the `backend` Pod accepts only TCP port 80 traffic from the `frontend` Pod.
- **Test:** Sent requests from an `attacker` Pod to `backend`.
- **Result:** eBPF dropped the packets at the kernel level immediately, and nothing reached the application. Hubble UI showed the `DROPPED` status as red lines.

> **Figure 3:** Hubble UI showing Zero-Trust L3/L4 Network Policy Enforcement and Dropped Flows
> ![Hubble UI dropped flows](docs/04_cilium_network_policy_dropped_flows.png)

### Milestone 4: Deep Application Filtering (L7 HTTP Protocol Policy)

- **Policy:** Extended the policy with HTTP-level filtering that allows only `GET /`; all other requests must be rejected.
- **Test:**
  - `frontend` calls `GET /` → receives **HTTP 200 OK**
  - `frontend` calls `GET /admin` or `HEAD /` → receives **HTTP 403 Forbidden**
  - `attacker` attempts access → blocked at L3/L4 (**timeout**)
- **Result:** eBPF performs socket redirection through the Envoy Proxy for detailed HTTP header inspection. Hubble UI clearly separates 200 (forwarded) from 403 (dropped) results.

> **Figure 4:** Cilium L7 HTTP Protocol Filtering & Observability
> ![Cilium L7 HTTP Filtering](docs/05_cilium_l7_http_filtering.png)

---

## 5. Summary & Key Takeaways

- **Performance at Scale:** eBPF eliminates the performance problems caused by routing-table bloat in iptables, giving low and consistent latency for route lookup and policy enforcement.
- **True Defense-in-Depth:** Cilium (network-level ingress/egress control) and Falco (syscall behavior inside the host) work together to protect everything from the network perimeter to the kernel runtime.
- **Actionable Observability:** Hubble provides real-time network debugging, letting engineers immediately tell whether a problem comes from application code (HTTP 4xx/5xx) or from a system security rule (eBPF drop).