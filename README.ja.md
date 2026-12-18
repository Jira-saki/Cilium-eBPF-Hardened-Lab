# Cilium eBPF Hardened Kubernetes Lab: ゼロトラストネットワーキング & ランタイム自動封じ込め

🌐 **Language:** [English](README.md) | 日本語

---

## 1. エグゼクティブサマリー

本リポジトリは、**Linux eBPF** を中核技術として構築した堅牢化(Hardened) Kubernetes プラットフォームの検証・実装プロジェクトです。従来の `iptables` ベースの `kube-proxy` や受動的なアラート監視に依存せず、カーネルおよび Envoy レベルで **アイデンティティベースの L3/L4/L7 ゼロトラスト・ネットワークポリシー** を適用し、さらに **ランタイム脅威の自動封じ込め(約 7 秒でのセルフヒーリング / MTTR)** を実現しています。

> **本アーキテクチャの意義:** 従来の境界型ファイアウォールや `iptables` チェインは規模拡大に伴い性能が線形劣化($O(N)$)し、Pod 間の L7 ペイロードやコンテナ内のシステムコールを検査できません。**Cilium eBPF**($O(1)$ のマップ参照 + Envoy による L7 検査)と **Falco (`modern_ebpf`) + Falco Talon** を統合することで、ネットワーク通信からカーネルのシステムコール実行までを一貫して保護する多層防御(Defense-in-Depth)を実現しています。

![本番クラスタアーキテクチャ (AWS EKS + ゼロトラスト)](docs/00_ebpf_eks_falco.png)

---

## 2. システムアーキテクチャとラボ検証環境

上記の参照アーキテクチャを、Terraform によってプロビジョニングした **3 ノード構成の ThinkPad Kubernetes クラスタ**(KVM/libvirt)上でエンドツーエンドに構築・検証しています。

### クラスタ・プラットフォーム構成

| コンポーネント | 仕様 / バージョン | 役割とセキュリティ上の目的 |
| --- | --- | --- |
| **ホストハードウェア** | Lenovo ThinkPad (Intel i7 / 64 GB RAM) | KVM/libvirt ハイパーバイザ(`192.168.160.0/24` 分離 NAT ネットワーク) |
| **Kubernetes ノード** | 3 ノード構成: `cilium-controlplane` (2 vCPU / 8 GB), `cilium-worker-01` (4 vCPU / 16 GB), `cilium-worker-02` (4 vCPU / 16 GB) | ノード間 eBPF ルーティングおよびワークロード耐障害性の検証用マルチノード構成 |
| **Kubernetes & ランタイム** | Kubernetes `v1.30.14` / `containerd` | `kubeadm` にて `--skip-phases=addon/kube-proxy` を指定し kube-proxy レスで構築 |
| **CNI & L7 プロキシ** | **Cilium** (`kubeProxyReplacement=true`) + **Envoy DaemonSet** | eBPF Host-Routing、Socket LB、およびインライン L7 HTTP ポリシー制御 |
| **オブザーバビリティ** | **Hubble Relay & Hubble UI** | `3/3 nodes` 横断でのカーネル由来 L3/L4/L7 フロー可視化 |
| **ランタイム脅威検知** | **Falco** (`modern_ebpf`) + **Falcosidekick** | CO-RE 対応カーネルシステムコールセンサーおよび Webhook によるアラート転送 |
| **自動封じ込め (SOAR)** | **Falco Talon** | イベント駆動型レスポンスエンジン(`kubernetes:terminate`, `grace_period_seconds: 0`) |
| **GitOps 継続的デリバリー** | **Argo CD** (`v3.6.7`, namespace `argocd`) | 宣言的リコンシリエーション、自動ドリフト検知および自己修復 (`selfHeal: true`) |
| **IaC & Shift-Left 検査** | Terraform (`dmacvicar/libvirt`), Cloud-Init, Checkov, Trivy | デプロイ前の静的脆弱性・設定ミス検査を組み込んだ再現可能な基盤構築 |

### 3 層アプリケーション構成 (`namespace: web-app`)

検証用ワークロードには **Pod Security Standards (`baseline`)** と厳格な最小権限の East-West 通信制御を適用しています。

```text
  [ frontend (nginx:alpine) ]
         │
         ├──► GET /        ──► [ backend (httpbin:80) ]   ──► 200 OK (L7 許可)
         ├──► GET /admin   ──► [ backend (httpbin:80) ]   ──► 403 Forbidden (L7 Envoy 拒否)
         └──► TCP :6379    ──► [ db (redis:alpine:6379) ] ──► Operation timed out (L3/L4 eBPF ドロップ)
                                      ▲
                                      │ TCP :6379 (app=backend からのみ許可)
                              [ backend (httpbin:80) ]
```

---

## 3. 多層防御セキュリティコントロール一覧

| セキュリティ層 | 実装したコントロール | 導入理由とセキュリティ効果 |
| --- | --- | --- |
| **L3/L4 マイクロセグメンテーション** | `CiliumNetworkPolicy` (`allow-backend-to-db-only`) | 侵害された `frontend` から `db` (Redis:6379) への直接的なラテラルムーブメントをカーネル層の eBPF アイデンティティマップ($O(1)$)で遮断。 |
| **L7 API パスフィルタリング** | `CiliumNetworkPolicy` (`allow-frontend-to-backend-l7`) | HTTP メソッド・パス単位のホワイトリスト制御(`GET ^/$` のみ許可)を強制し、`/admin` 等の不正アクセスをアプリ到達前に Envoy で拒否。 |
| **カーネルシステムコール検知** | Falco (`modern_ebpf` エンジン) | カーネルモジュール追加のリスクなしに `openat` や `execve` を監視し、`/etc/shadow` 等の機密ファイル参照を即座に検知。 |
| **自動封じ込め・復旧** | Falcosidekick -> Falco Talon (`talon-rules.yaml`) | 人手による対応遅延を排除し、侵害された Pod を即座に強制終了(`grace_period_seconds: 0`)させるとともに ReplicaSet による自動復旧を実施。 |
| **Shift-Left IaC ガバナンス** | Checkov / Trivy + Kyverno/Cosign マニフェスト | デプロイ前に Terraform / Kubernetes の設定不備を検出し、コンテナイメージ署名検証ポリシーを定義。 |

---

## 4. 実装・検証・概念実証 (PoC)

### マイルストーン 3: ゼロトラストポリシー適用 (L3/L4 & L7)

`manifests/policies/cilium-3tier-policies.yaml` に 2 つの `CiliumNetworkPolicy` を適用しました。
1. **`allow-frontend-to-backend-l7`**: `app=frontend` から `app=backend` (TCP `80`) への Ingress について、HTTP `GET ^/$` のみを許可。
2. **`allow-backend-to-db-only`**: `app=backend` から `app=db` (TCP `6379`) への Ingress のみを許可。

![Backend Ingress 用 Cilium L7 ポリシーエディタ](docs/03_cilium_policy_editor_l7_backend.png)

**検証コマンド (`frontend` Pod 内で実行):**

```bash
# 1. 許可された L7 HTTP パス ──► 期待値: 200 OK
kubectl exec -n web-app deploy/frontend -- curl -s -o /dev/null -w "%{http_code}\n" http://backend-svc/

# 2. 不正な L7 HTTP パス ──► 期待値: 403 Forbidden (Envoy L7 プロキシによる拒否)
kubectl exec -n web-app deploy/frontend -- curl -s -o /dev/null -w "%{http_code}\n" http://backend-svc/admin

# 3. Redis への不正な L3/L4 ラテラルアクセス ──► 期待値: Operation timed out (eBPF カーネルドロップ)
kubectl exec -n web-app deploy/frontend -- nc -zv -w 2 db-svc 6379
```

**実測結果:**

| テストケース | 通信経路 | 出力結果 | 適用された制御機構 |
| --- | --- | --- | --- |
| 正規 API リクエスト | `frontend -> backend-svc:80` (`GET /`) | **`200`** (許可) | Cilium L7 Envoy ポリシー一致 |
| 管理パスへの不正アクセス | `frontend -> backend-svc:80` (`GET /admin`) | **`403`** (拒否) | Cilium L7 Envoy プロキシによる遮断 |
| DB への直接ラテラル通信 | `frontend -> db-svc:6379` (TCP) | **`Operation timed out`** | Cilium L3/L4 eBPF カーネルドロップ |

![L7 200/403 および L3/L4 タイムアウトのターミナル検証結果](docs/04_frontend-curl-result.png)

---

### マイルストーン 4: Hubble UI によるオブザーバビリティ

Hubble Relay および Hubble UI により、サイドカープロキシやアプリ改修なしで **`3/3 nodes`** 全体のリアルタイム eBPF フローテレメトリを集約・可視化しています。

- **緑の `forwarded` / `redirected` フロー:** 正常な `frontend -> backend:80` 通信(L7 検査のため Envoy へ `redirected` 後、`forwarded`)および `kube-dns` 名前解決を表示。
- **赤の実線 `dropped` (L3/L4):** `frontend -> db:6379` への TCP パケットが、コネクション確立前にカーネル層でドロップされたことを表示。
- **赤の破線 `dropped` (L7):** `frontend -> backend:80` において、`-> GET /admin 0ms` が L7 ヘッダー検査後に Envoy によって `dropped` と判定されたことを表示。

![Hubble UI ライブサービスマップと L3/L4/L7 フロー判定](docs/05_hubble_ui_zero_trust_l3_l4_l7.png)

---

### マイルストーン 5: ランタイムセキュリティと自動修復 (Automated Remediation)

Falco (`modern_ebpf`)、Falcosidekick、および Falco Talon を有効化した状態で、稼働中の `frontend` コンテナ内から機密情報窃取を模擬するコマンドを実行し、自動封じ込めを検証しました。

**攻撃シミュレーションコマンド:**

```bash
kubectl exec -n web-app deploy/frontend -- cat /etc/shadow
```

**自動封じ込めチェーン (`kubernetes/security/falco/talon-rules.yaml`):**
1. **検知 (Detect):** Falco (`modern_ebpf`) がシステムコールを捕捉し、**`"Read sensitive file untrusted"`** ルールを発火。
2. **連携 (Route):** Falcosidekick が Webhook 経由で Falco Talon へアラートイベントを送信(**HTTP POST 200**)。
3. **封じ込め (Contain):** Falco Talon が **`"Terminate Pod Reading Sensitive File"`** (`k8s.ns.name=web-app`) に一致させ、`kubernetes:terminate` (`grace_period_seconds: 0`) を即時実行。
4. **自己修復 (Self-Heal):** 侵害された Pod `frontend-c48f4896d-bv2bb` は即座に強制終了され、Kubernetes ReplicaSet が `cilium-worker-01` 上に新しい Pod `frontend-c48f4896d-4qjlj` を再生成しました(イメージ取得〜コンテナ起動まで **約 7 秒**、`backend` および `db` への影響はゼロ)。

**確認コマンド:**

```bash
kubectl get pods -n web-app
kubectl get events -n web-app --sort-by='.lastTimestamp' | tail -n 10
```

![Falco Talon による自動強制終了と約 7 秒でのセルフヒーリング](docs/06_falco_talon_auto_terminate_self_healing.png)

---

## 5. GitOps 継続的デリバリー (Argo CD)

3 層アプリケーション、Cilium L3/L4/L7 ネットワークポリシー、および Falco Talon の自動封じ込めルールは、すべて `argocd` Namespace で稼働する **Argo CD `v3.6.7`** によって継続的に同期・管理されており、手動の `kubectl apply` による設定ドリフトを排除しています。

### 管理対象アプリケーション (Managed Applications)

| アプリケーション | 同期元パス (Source) | 同期先 Namespace | 同期ポリシー (Sync Policy) | ステータス |
| --- | --- | --- | --- | --- |
| **`web-app-zerotrust`** | `manifests/` (再帰同期: 3 層アプリ + Cilium L3/L4/L7 `CiliumNetworkPolicy`) | `web-app` | `prune: true`, `selfHeal: true`, `CreateNamespace=true` | `Synced` / `Healthy` |
| **`falco-talon-rules`** | `kubernetes/security/falco/talon-rules-configmap.yaml` (Argo CD で宣言的に同期するためルールを Kubernetes `ConfigMap` 化) | `falco` | `prune: true`, `selfHeal: true` | `Synced` / `Healthy` |

![Argo CD GitOps アプリケーションダッシュボード (Synced & Healthy)](docs/07_argocd_gitops_ui.png)

### GitOps セルフヒール検証 (設定ドリフト自動修復)

設定ドリフトの自動修復機能を検証するため、`web-app` Namespace 内のすべての `CiliumNetworkPolicy` リソース(`allow-backend-to-db-only` および `allow-frontend-to-backend-l7`)を意図的に削除しました。Argo CD は即座にドリフト(`OutOfSync`)を検知し、**約 10〜20 秒以内**に両ポリシーを自動再作成(`VALID: True`)して、人手を介さずゼロトラスト制御を復旧させました。

**検証コマンド:**

```bash
# 1. Argo CD アプリケーションの同期・ヘルス状態を確認
kubectl get applications -n argocd

# 2. ポリシー削除によるドリフトを発生させ、自動セルフヒールを検証
kubectl delete ciliumnetworkpolicy -n web-app --all && sleep 10 && kubectl get ciliumnetworkpolicy -n web-app

# 3. Argo CD Web UI へのローカルポートフォワード
kubectl port-forward svc/argocd-server -n argocd 8443:443
```

---

## 6. リポジトリ構成

```text
Cilium-eBPF-Hardened-Lab/
├── cloud-init/
│   └── common-k8s.cfg                        # VM 初期設定 (swap 無効化, sysctl, containerd, kubeadm v1.30)
├── docs/
│   ├── 00_ebpf_eks_falco.png                 # アーキテクチャ概要図
│   ├── 03_cilium_policy_editor_l7_backend.png
│   ├── 04_frontend-curl-result.png
│   ├── 05_hubble_ui_zero_trust_l3_l4_l7.png
│   ├── 06_falco_talon_auto_terminate_self_healing.png
│   └── 07_argocd_gitops_ui.png               # Argo CD v3.6.7 Synced & Healthy ダッシュボード
├── kubernetes/
│   ├── apps/                                 # 堅牢化ワークロードの base/overlays (Kustomize)
│   ├── argocd/
│   │   ├── app-web-zerotrust.yaml            # manifests/ (web-app + Cilium ポリシー) 用 Argo CD Application
│   │   ├── app-falco-talon.yaml              # Falco Talon ConfigMap ルール用 Argo CD Application
│   │   ├── app-local.yaml
│   │   ├── app-prod.yaml
│   │   └── monitoring-app.yaml
│   ├── ingress/                              # Ingress 設定サンプル
│   ├── observability/                        # PrometheusRule, ServiceMonitor, Fluent Bit, Metrics Server
│   └── security/
│       ├── falco/
│       │   ├── talon-rules.yaml              # Falco Talon 自動 Pod 強制終了ルール定義
│       │   └── talon-rules-configmap.yaml    # Argo CD による宣言的同期用 ConfigMap
│       ├── kyverno-cosign.yaml               # イメージ署名検証ポリシー
│       └── seccomp/                          # カスタム Seccomp プロファイル (block-mkdir.json) と検証用 Pod
├── manifests/
│   ├── 3tier-app/3tier-app.yaml              # web-app Namespace + frontend / backend / db の定義
│   └── policies/cilium-3tier-policies.yaml   # L3/L4 & L7 CiliumNetworkPolicy 定義
├── scripts/                                  # 運用補助スクリプト
├── terraform/
│   ├── environments/local-hob/main.tf        # 3 ノード KVM/libvirt クラスタ構築定義
│   └── modules/                              # 再利用可能な Terraform モジュール (vpc, network, security, compute, observability)
├── tests/
│   └── spike-test.js                         # k6 負荷 / HPA スパイクテストスクリプト
├── README.md                                 # 英語ドキュメント
└── README.ja.md                              # 日本語ドキュメント
```

---

## 7. クイックスタート & 動作確認

```bash
# 1. 3 ノード KVM クラスタのプロビジョニング
cd terraform/environments/local-hob
terraform init && terraform apply

# 2. kube-proxy なしで kubeadm を初期化し、Cilium + Hubble UI を導入
cilium install --set kubeProxyReplacement=true \
  --set k8sServiceHost=<CONTROL_PLANE_IP> --set k8sServicePort=6443
cilium status --wait
cilium hubble enable --ui

# 3. 3 層アプリとゼロトラストポリシーの適用
kubectl apply -f manifests/3tier-app/3tier-app.yaml
kubectl apply -f manifests/policies/cilium-3tier-policies.yaml

# 4. ワークロード確認および Hubble UI の起動
kubectl get pods -n web-app
cilium hubble ui
```
