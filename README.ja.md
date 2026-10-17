# eBPF・Cilium・Falco によるエンタープライズ Kubernetes セキュリティ & オブザーバビリティ

🌐 **Language:** [English](README.md) | 日本語

---

## 1. プロジェクト概要と目的

本プロジェクトは、Linux 上の **Extended Berkeley Packet Filter (eBPF)** を用いて、堅牢化(Hardened)された Kubernetes 環境を構築・検証するものです。eBPF が従来のネットワークパイプライン(iptables/kube-proxy)を置き換え、パフォーマンスのボトルネック、カーネルレベルのランタイムセキュリティ、ネットワークトラフィックの詳細な可観測性(Deep Observability)に取り組みます。

### 主な目的

- eBPF を活用した **Cilium CNI** を導入し、kube-proxy 不要のサービスルーティング(eBPF Host-Routing)を実現する。
- L3/L4 および L7(アプリケーションプロトコルフィルタリング)の両レベルで **ゼロトラストネットワークアーキテクチャ(ZTNA)** ポリシーを適用する。
- **Hubble** を導入し、ネットワークフローの可観測性とサービス依存関係マッピングを実現する。
- **Falco**(Modern eBPF エンジン)でリアルタイムのカーネルレベル脅威検知を構築する。
- セキュアな SSH トンネル経由で **Headlamp Dashboard** からクラスタをリモート管理する。

---

## 2. システムアーキテクチャとラボ仕様

```text
[ 管理クライアント ]
  MacBook Pro (Apple Silicon M3)
  ├── Headlamp GUI ダッシュボード (SSH トンネル経由 ポート 16443)
  └── Hubble UI フロー可視化 (SSH トンネル経由 ポート 12000)
         │
         │  SSH ローカルポートフォワーディング
         ▼
[ ラボホストマシン ]
  Lenovo ThinkPad (Ubuntu Server OS, サブネット: 10.47.149.0/24)
  └── KVM / プライベート仮想ネットワーク (192.168.160.0/24)
         ├── コントロールプレーン (ubuntu - 192.168.160.10) [NoSchedule Taint]
         └── ワーカーノード       (cilium-worker-01 - 192.168.160.11)
```

| コンポーネント | 技術詳細 |
| --- | --- |
| Kubernetes バージョン | v1.30.14 |
| コンテナランタイム | containerd |
| ホスト環境 | ThinkPad ホスト (10.47.149.53) / KVM ブリッジネットワーク (192.168.160.0/24) |
| 管理クライアント | macOS (Apple Silicon M3)、SSH トンネル経由で接続 |
| ネットワーク & ポリシー | Cilium v1.16+ (kube-proxy 置換、eBPF TC/XDP、Socket LB) |
| オブザーバビリティ | Hubble Relay & Hubble UI |
| ランタイムセキュリティ | Falco (Modern eBPF ドライバエンジン) |
| クラスタ管理 | Headlamp Kubernetes Web/デスクトップダッシュボード |

---

## 3. 中核技術と技術的詳細

### 3.1 Extended Berkeley Packet Filter (eBPF)

eBPF は、カーネルのソースコードを変更したり追加のカーネルモジュールをロードしたりすることなく、Linux カーネル内でサンドボックス化されたコードを直接実行できる技術です。ネットワークソケットイベント、システムコール、トレースポイント、kprobe などの重要なイベントを、非常に低いオーバーヘッドで効率的にフックできます。

### 3.2 Cilium とアイデンティティベースセキュリティ

Cilium は、コンテナ環境で絶えず変動する IP アドレスとポートに依存する従来のトラフィックフィルタリングをやめ、**セキュリティアイデンティティ** を使用します。

- **アイデンティティの割り当て:** Cilium は Kubernetes ラベルに基づき、各 Pod に固有の数値アイデンティティ(メタデータ ID)を割り当てます。
- **カーネルレベルの適用:** ポリシーは eBPF Map を通じてカーネル層で検証されるため、ネットワークポリシーの評価は $O(1)$ で動作します(iptables は $O(N)$)。

### 3.3 Hubble によるオブザーバビリティ

Hubble は Cilium の eBPF Map から直接フローログを取得し、以下の情報をリアルタイムで確認できます。

- 送信元・宛先のセキュリティアイデンティティ
- IP、ポート、L4 プロトコル
- L7 情報(HTTP メソッド、URL、ステータスコード、Kafka/gRPC メタデータ)
- カーネルによるパケットドロップ理由(Policy Denied、Connection Dropped)

### 3.4 Falco ランタイムセキュリティ

Falco はクラウドネイティブなランタイムセキュリティセンサーです。Modern eBPF エンジンで Linux システムコール(`openat`、`execve`、`connect` など)を捕捉し、シグネチャルールと照合して以下のような異常を検知します。

- パスワードファイル(`/etc/shadow`)へのアクセス
- コンテナ内でのインタラクティブシェルの起動
- 不審なバイナリの実行

---

## 4. 実装・検証・概念実証(PoC)

### マイルストーン 1: マルチノード構成とワークロード分離

- **構築:** コントロールプレーンに Taint(`node-role.kubernetes.io/control-plane:NoSchedule`)を設定した 2 ノードクラスタを構成。
- **結果:** アプリケーションのワークロードはすべて `cilium-worker-01` で稼働し、管理系の `ubuntu` が Headlamp Dashboard を通じて全体を制御。

> **図 1:** クラスタのワークロードとマルチノードトポロジーマップ
> ![クラスタのワークロードとマルチノードトポロジーマップ](docs/00_k8s_cluster_workload_topology.png)

### マイルストーン 2: カーネルレベルのランタイム脅威検知(Falco)

- **テスト:** ワーカーノード上で `/etc/shadow` の読み取りと `/bin` 配下へのファイル書き込みを試み、攻撃を模擬。
- **結果:** Falco Modern eBPF プローブがシステムコールを即座に捕捉し、Notice・Error レベルのイベントをリアルタイムでコンソールに通知。

> **図 2:** 機密ファイルへのアクセスを捕捉する Falco ランタイム脅威検知
> ![Falco ランタイム脅威検知](docs/02_falco_runtime_threat_detection.png)

### マイルストーン 3: ゼロトラスト eBPF ネットワークポリシー(L3/L4 適用)

- **ポリシー:** `backend` Pod が `frontend` Pod からの TCP ポート 80 のトラフィックのみを受け付けるよう `CiliumNetworkPolicy` を作成。
- **テスト:** `attacker` Pod から `backend` へリクエストを送信。
- **結果:** eBPF がカーネルレベルでパケットを即座にドロップし、アプリケーションには一切届かない。Hubble UI は `DROPPED` ステータスを赤線で表示。

> **図 3:** ゼロトラスト L3/L4 ネットワークポリシーの適用とドロップされたフローを示す Hubble UI
> ![Hubble UI のドロップされたフロー](docs/04_cilium_network_policy_dropped_flows.png)

### マイルストーン 4: 詳細なアプリケーションフィルタリング(L7 HTTP プロトコルポリシー)

- **ポリシー:** HTTP レベルのフィルタリングへ拡張し、`GET /` のみを許可、それ以外のリクエストは拒否。
- **テスト:**
  - `frontend` が `GET /` を呼び出し → **HTTP 200 OK**
  - `frontend` が `GET /admin` または `HEAD /` を呼び出し → **HTTP 403 Forbidden**
  - `attacker` がアクセス → L3/L4 でブロック(**タイムアウト**)
- **結果:** eBPF がソケットリダイレクションにより Envoy Proxy 経由でリクエストを転送し、HTTP ヘッダーを詳細に検査。Hubble UI は 200(転送)と 403(拒否)の結果を明確に区別して表示。

> **図 4:** Cilium L7 HTTP プロトコルフィルタリングとオブザーバビリティ
> ![Cilium L7 HTTP フィルタリング](docs/05_cilium_l7_http_filtering.png)

---

## 5. まとめと重要なポイント

- **大規模環境でのパフォーマンス:** eBPF は iptables のルーティングテーブル肥大化に起因する性能問題を解消し、経路検索とポリシー適用を低く安定したレイテンシで実現します。
- **真の多層防御:** Cilium(ネットワークレベルの入出力制御)と Falco(ホスト内のシステムコール挙動の監視)の連携により、ネットワーク境界からカーネルランタイムまで包括的に保護します。
- **実用的なオブザーバビリティ:** Hubble はリアルタイムのネットワークデバッグを可能にし、問題の原因がアプリケーションコード(HTTP 4xx/5xx)かシステムのセキュリティルール(eBPF によるドロップ)かを即座に特定できます。
