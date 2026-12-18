# Cilium eBPF Hardened Kubernetes Lab: Zero-Trust Networking & Automated Runtime Remediation

🌐 **Language:** English | [日本語](README.ja.md)

---

## 1. Executive Summary

This repository implements a production-style, hardened Kubernetes platform powered by **Linux eBPF**. Instead of relying on legacy `iptables`-based `kube-proxy` and passive alerting, the cluster enforces **identity-aware L3/L4/L7 Zero-Trust network policies** at kernel/Envoy speed and pairs them with **automated runtime threat containment** (sub-10s MTTR self-healing).

> **Why this architecture matters:** Traditional perimeter firewalls and `iptables` chains degrade linearly ($O(N)$) at scale and cannot inspect East-West L7 payloads or container syscalls. Combining **Cilium eBPF** ($O(1)$ map lookups + Envoy L7 inspection) with **Falco (`modern_ebpf`) + Falco Talon** provides true defense-in-depth from packet ingress to Linux kernel syscalls.

![Production Cluster Architecture (AWS EKS + Zero-Trust)](docs/00_ebpf_eks_falco.png)

---

## 2. System Architecture & Lab Specifications

The reference architecture above is validated end-to-end on a dedicated **3-node ThinkPad Kubernetes cluster** (KVM/libvirt provisioned via Terraform) mirroring a production multi-node Zero-Trust topology.

### Cluster & Platform Stack

| Component | Specification / Version | Purpose & Security Role |
| --- | --- | --- |
| **Host Hardware** | Lenovo ThinkPad (Intel i7 / 64 GB RAM) | Bare-metal KVM/libvirt hypervisor (`192.168.160.0/24` isolated NAT) |
| **Kubernetes Nodes** | 3 Nodes: `cilium-controlplane` (2 vCPU / 8 GB), `cilium-worker-01` (4 vCPU / 16 GB), `cilium-worker-02` (4 vCPU / 16 GB) | Multi-node scheduling to validate cross-node eBPF routing and workload resilience |
| **Kubernetes & Runtime** | Kubernetes `v1.30.14` / `containerd` | Bootstrapped via `kubeadm` with `--skip-phases=addon/kube-proxy` |
| **CNI & L7 Proxy** | **Cilium** (`kubeProxyReplacement=true`) + **Envoy DaemonSet** | eBPF Host-Routing, Socket LB, and inline L7 HTTP policy enforcement |
| **Observability** | **Hubble Relay & Hubble UI** | Kernel-sourced L3/L4/L7 flow visibility across `3/3 nodes` |
| **Runtime Detection** | **Falco** (`modern_ebpf`) + **Falcosidekick** | CO-RE kernel syscall sensor streaming alerts via HTTP webhook |
| **Automated Remediation** | **Falco Talon** | Event-driven response engine executing `kubernetes:terminate` (`grace_period_seconds: 0`) |
| **IaC & Shift-Left** | Terraform (`dmacvicar/libvirt`), Cloud-Init, Checkov, Trivy | Reproducible infrastructure with pre-apply static security scanning |

### 3-Tier Application Topology (`namespace: web-app`)

The test workload enforces **Pod Security Standards (`baseline`)** and strict least-privilege East-West communication:

```text
  [ frontend (nginx:alpine) ]
         │
         ├──► GET /        ──► [ backend (httpbin:80) ]   ──► 200 OK (L7 Allowed)
         ├──► GET /admin   ──► [ backend (httpbin:80) ]   ──► 403 Forbidden (L7 Envoy Drop)
         └──► TCP :6379    ──► [ db (redis:alpine:6379) ] ──► Operation timed out (L3/L4 eBPF Drop)
                                      ▲
                                      │ TCP :6379 (Allowed only from app=backend)
                              [ backend (httpbin:80) ]
```

---

## 3. Defense-in-Depth Security Controls

| Security Layer | Control Implemented | Why It Matters |
| --- | --- | --- |
| **L3/L4 Microsegmentation** | `CiliumNetworkPolicy` (`allow-backend-to-db-only`) | Prevents lateral movement from a compromised `frontend` directly to `db` (Redis:6379) using kernel-level eBPF identity maps ($O(1)$ lookup). |
| **L7 API Path Filtering** | `CiliumNetworkPolicy` (`allow-frontend-to-backend-l7`) | Enforces HTTP method & path allowlisting (`GET ^/$` only); blocks unauthorized endpoints like `/admin` at the Envoy proxy before reaching application logic. |
| **Kernel Syscall Detection** | Falco (`modern_ebpf` driver) | Monitors Linux syscalls (`openat`, `execve`) without kernel module risk, immediately detecting sensitive file reads such as `/etc/shadow`. |
| **Automated Containment** | Falcosidekick -> Falco Talon (`talon-rules.yaml`) | Eliminates human response delay by immediately terminating compromised pods (`grace_period_seconds: 0`) while ReplicaSets self-heal cleanly. |
| **Shift-Left IaC Governance** | Checkov & Trivy + Kyverno/Cosign manifests | Catches Terraform/Kubernetes misconfigurations before deployment and defines supply-chain verification controls. |

---

## 4. Implementation, Verification & Proof of Concept

### Milestone 3: Zero-Trust Policy Enforcement (L3/L4 & L7)

Applied two `CiliumNetworkPolicy` manifests in `manifests/policies/cilium-3tier-policies.yaml`:
1. **`allow-frontend-to-backend-l7`**: Allows ingress to `app=backend` on TCP `80` from `app=frontend` **only** for HTTP `GET ^/$`.
2. **`allow-backend-to-db-only`**: Allows ingress to `app=db` on TCP `6379` **only** from `app=backend`.

![Cilium L7 Policy Editor for Backend Ingress](docs/03_cilium_policy_editor_l7_backend.png)

**Verification Commands (executed inside `frontend` Pod):**

```bash
# 1. Authorized L7 HTTP path -> Expected: 200 OK
kubectl exec -n web-app deploy/frontend -- curl -s -o /dev/null -w "%{http_code}\n" http://backend-svc/

# 2. Unauthorized L7 HTTP path -> Expected: 403 Forbidden (Envoy L7 Proxy)
kubectl exec -n web-app deploy/frontend -- curl -s -o /dev/null -w "%{http_code}\n" http://backend-svc/admin

# 3. Unauthorized L3/L4 lateral movement to Redis -> Expected: Operation timed out (eBPF Kernel Drop)
kubectl exec -n web-app deploy/frontend -- nc -zv -w 2 db-svc 6379
```

**Observed Results:**

| Test Case | Flow Path | Expected / Observed Output | Enforcement Mechanism |
| --- | --- | --- | --- |
| Authorized API Call | `frontend -> backend-svc:80` (`GET /`) | **`200`** (Allowed) | Cilium L7 Envoy Policy Match |
| Restricted Admin Path | `frontend -> backend-svc:80` (`GET /admin`) | **`403`** (Denied) | Cilium L7 Envoy Proxy Drop |
| Direct DB Lateral Attempt | `frontend -> db-svc:6379` (TCP) | **`Operation timed out`** | Cilium L3/L4 eBPF Kernel Drop |

![Terminal Verification of L7 200/403 and L3/L4 Timeout](docs/04_frontend-curl-result.png)

---

### Milestone 4: Hubble UI Observability

Hubble Relay and Hubble UI aggregate real-time eBPF flow telemetry across **`3/3 nodes`** without sidecar proxies or application code changes.

- **Green `forwarded` & `redirected` flows:** Valid `frontend -> backend:80` requests (`redirected` to Envoy for L7 inspection, then `forwarded`) and `kube-dns` lookups.
- **Solid red `dropped` line (L3/L4):** Direct `frontend -> db:6379` TCP packets dropped at the kernel layer before a connection can establish.
- **Dashed red `dropped` line (L7):** `frontend -> backend:80` showing `-> GET /admin 0ms` verdict `dropped` by Envoy after L7 header inspection.

![Hubble UI Live Service Map and L3/L4/L7 Flow Verdicts](docs/05_hubble_ui_zero_trust_l3_l4_l7.png)

---

### Milestone 5: Runtime Security & Automated Remediation

To validate active runtime defense, a credential-theft attempt was simulated inside the running `frontend` container while Falco (`modern_ebpf`), Falcosidekick, and Falco Talon were active.

**Attack Simulation Command:**

```bash
kubectl exec -n web-app deploy/frontend -- cat /etc/shadow
```

**Automated Containment Chain (`kubernetes/security/falco/talon-rules.yaml`):**
1. **Detect:** Falco (`modern_ebpf`) captured the syscall and triggered the **`"Read sensitive file untrusted"`** rule.
2. **Route:** Falcosidekick forwarded the alert event to Falco Talon via webhook (**HTTP POST 200**).
3. **Contain:** Falco Talon matched **`"Terminate Pod Reading Sensitive File"`** (`k8s.ns.name=web-app`) and executed `kubernetes:terminate` with `grace_period_seconds: 0`.
4. **Self-Heal:** Compromised pod `frontend-c48f4896d-bv2bb` was terminated immediately. The Kubernetes ReplicaSet automatically scheduled and started replacement pod `frontend-c48f4896d-4qjlj` on `cilium-worker-01` (image pull + container start in **~7 seconds**) with zero downtime or impact to `backend` or `db`.

**Verification Command:**

```bash
kubectl get pods -n web-app
kubectl get events -n web-app --sort-by='.lastTimestamp' | tail -n 10
```

![Falco Talon Auto-Termination and Kubernetes Self-Healing in ~7s](docs/06_falco_talon_auto_terminate_self_healing.png)

---

## 5. Repository Structure

```text
Cilium-eBPF-Hardened-Lab/
├── cloud-init/
│   └── common-k8s.cfg                        # VM bootstrap (swap off, sysctl, containerd, kubeadm v1.30)
├── docs/                                     # Architecture diagram and verified PoC screenshots
├── kubernetes/
│   ├── apps/                                 # Hardened workload base/overlays (Kustomize)
│   ├── argocd/                               # GitOps Application definitions (local, prod, monitoring)
│   ├── ingress/                              # Example Ingress configuration
│   ├── observability/                        # PrometheusRule, ServiceMonitor, Fluent Bit, Metrics Server
│   └── security/
│       ├── falco/talon-rules.yaml            # Falco Talon automated pod-termination rule
│       ├── kyverno-cosign.yaml               # Image signature verification policy
│       └── seccomp/                          # Custom Seccomp profile (block-mkdir.json) & test pod
├── manifests/
│   ├── 3tier-app/3tier-app.yaml              # Namespace web-app + frontend / backend / db Deployments & Services
│   └── policies/cilium-3tier-policies.yaml   # L3/L4 & L7 CiliumNetworkPolicy definitions
├── scripts/                                  # Operational helper scripts
├── terraform/
│   ├── environments/local-hob/main.tf        # 3-node KVM/libvirt cluster provisioning
│   └── modules/                              # Reusable AWS/infra modules (vpc, network, security, compute, observability)
├── tests/
│   └── spike-test.js                         # k6 load / HPA spike test script
├── README.md                                 # English documentation
└── README.ja.md                              # Japanese documentation
```

---

## 6. Quick Start & Verification

```bash
# 1. Provision the 3-node KVM cluster
cd terraform/environments/local-hob
terraform init && terraform apply

# 2. Initialize kubeadm without kube-proxy and install Cilium + Hubble UI
cilium install --set kubeProxyReplacement=true \
  --set k8sServiceHost=<CONTROL_PLANE_IP> --set k8sServicePort=6443
cilium status --wait
cilium hubble enable --ui

# 3. Deploy the 3-tier app and Zero-Trust policies
kubectl apply -f manifests/3tier-app/3tier-app.yaml
kubectl apply -f manifests/policies/cilium-3tier-policies.yaml

# 4. Apply Falco Talon rule and verify cluster state
kubectl get pods -n web-app
cilium hubble ui
```
