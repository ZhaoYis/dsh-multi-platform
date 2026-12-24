# DeepSeek Harness 多租户平台：生产技术方案

> 状态：Architecture Baseline / Draft  
> 日期：2026-12-24  
> 目标规模：500 tenants  
> 部署形态：Hybrid（On-premises + Public Cloud）  
> 执行模型：Tools-only（禁止任意 Shell/Python/Node.js 执行）  
> 模型服务：External LLM API  
> 持久化：Enterprise NAS（本地）+ Cloud Storage（云端）  
> 运维入口：Centralized DevOps Portal  
>
> 本文是架构基线，不是已验证的生产部署手册。文中数量和资源规格是容量规划假设，必须通过 PoC、压测、安全评估及具体厂商兼容性验证后冻结。

---

## 1. 目标与设计原则

建设一套面向约 500 个用户的 DeepSeek Harness 多租户平台。每个租户拥有独立的 Harness Runtime、配置、会话、工作空间、凭证引用、工具权限和资源配额。DevOps 通过统一 Portal 管理租户生命周期，平台通过 Kubernetes 控制器自动完成部署和回收。

核心原则：

1. **租户隔离优先**：每租户独立 Namespace、Runtime、PVC/卷、Secret 引用、ResourceQuota、NetworkPolicy 和服务路由。
2. **控制面与数据面分离**：Portal 不直接持有所有集群的管理员 kubeconfig；每个 Workload Cluster 使用本地 Agent 执行受控操作。
3. **工具调用强制经过 Tool Gateway**：Harness 不直接持有业务系统凭证，不允许任意 URL、Shell 或动态代码执行。
4. **模型调用统一经过 LLM Gateway**：按租户计量、限流、审计、密钥轮换和费用控制。
5. **混合云独立集群**：不要将同一个 Kubernetes 集群跨本地机房和公有云拉伸。
6. **可恢复与可审计**：重要状态进入 PostgreSQL；用户数据做独立备份、恢复演练和保留策略。

## 2. 已确定的业务约束

| 项目 | 决策 |
|---|---|
| 用户规模 | 500 |
| 基础设施 | Hybrid：On-prem + Public Cloud |
| Harness 权限 | Tools-only，不开放任意 Shell/Python/Node.js |
| 模型 | 外部 LLM API，不自建 GPU 推理集群 |
| 存储 | 企业 NAS；云端工作负载使用云端存储或独立云 NAS |
| 运维 | Web Portal |
| 运行方式 | 每个用户一个独立 Harness Runtime |
| 集群管理 | Rancher + RKE2 |
| 网络 | Cilium |
| 身份 | Keycloak / OIDC |
| 密钥 | Vault 或云 KMS/Secrets Manager |
| 部署 | Helm + Rancher Fleet（首阶段先选 Fleet，不同时引入 Argo CD） |

## 3. 总体逻辑架构

### 3.1 控制面

- **Identity**：Keycloak，负责 OIDC、SSO、用户身份和角色。
- **Portal**：Next.js + TypeScript，提供 DevOps 与租户管理 UI。
- **Platform API**：Go REST API，验证权限、参数、租户归属、配额和操作意图。
- **Tenant Controller**：Go + Kubebuilder/controller-runtime，管理租户期望状态并调谐集群资源。
- **Cluster Agent**：每个 Workload Cluster 一个本地 Agent，只管理本集群租户资源；不暴露集群管理员凭据给 Portal。
- **Metadata DB**：PostgreSQL，保存租户元数据、集群映射、配额、生命周期任务、审计事件和策略引用。
- **Queue**：NATS（或 RabbitMQ），承载异步 Provisioning、升级、停机、备份等任务。
- **Secrets**：Vault 或云厂商密钥服务；数据库仅保存 secret reference，不保存明文密钥。
- **GitOps**：Rancher Fleet + Helm，管理基础设施与平台组件版本。
- **Observability**：Prometheus、Grafana、Loki、OpenTelemetry。

### 3.2 数据面

- 3 个 Workload Kubernetes Cluster：本地 A、本地 B、云端 C。
- 每租户一个 Namespace 和一个 Harness Deployment/Pod。
- 每租户一个独立 PVC/后端卷或经服务端 ACL 隔离的卷路径。
- 每租户独立 Service/Ingress 路由。
- Cilium NetworkPolicy 默认拒绝租户流量，只允许 DNS、受控 Tool Gateway、LLM Gateway 和必要平台服务。
- 采用 Restricted Pod Security；是否启用 Kata Runtime 取决于实际威胁模型、Harness 运行方式、硬件/云实例嵌套虚拟化能力和 PoC 结果。Tools-only 不等于无风险；如果工具进程或第三方依赖可执行不可信代码，仍应考虑 VM-backed Runtime 或独立节点池。

### 3.3 外部服务

- External LLM Provider：DeepSeek API 或其他批准的模型服务。
- LLM Gateway：建议评估 LiteLLM 或自研轻量代理。
- Tool Gateway：统一执行身份校验、租户授权、参数 Schema 校验、速率限制、审批和审计。
- External Egress：受控代理/出口网关，限制域名、IP、端口和访问目标。

## 4. 集群和服务器容量规划

以下是初始估算，不应直接视为采购定案。

### 4.1 每租户资源假设

| 资源 | 初始配置 |
|---|---:|
| CPU request | 1 Core |
| CPU limit | 2 Core |
| Memory request | 2 GiB |
| Memory limit | 4 GiB |
| Persistent storage | 20 GiB |
| Harness replica | 1 |

500 个租户的聚合值：

- CPU requests：500 Core。
- CPU limits：1000 Core。
- Memory requests：1000 GiB。
- Memory limits：2000 GiB。
- 用户逻辑存储：10 TiB。

以上并未计入 Kubernetes 系统组件、监控、NAS 客户端缓存、Sidecar、Kata 虚拟机开销及突发并发。必须通过真实 Harness 镜像的并发与稳态压测校准。

### 4.2 建议集群分片

| 集群 | 部署位置 | 初始租户分配 | Control Plane |
|---|---|---:|---:|
| Management | On-prem | 平台控制面 | 3 节点 |
| Workload A | On-prem | 167 | 3 节点 |
| Workload B | On-prem | 167 | 3 节点 |
| Workload C | Public Cloud | 166 | 3 节点 |

每个 Workload Cluster 的 Worker 节点初始规划：

- On-prem A：4 台 Worker。
- On-prem B：4 台 Worker。
- Cloud C：4 台 Worker。
- Worker 参考规格：64 Core、256 GiB RAM、NVMe 本地系统盘/缓存，网络 10GbE（本地）或等效云网络性能。

初始总计 12 台 Workload Worker。Management 另有 3 台控制面节点；三个 Workload Cluster 各有 3 台 CP，共 9 台。合计 12 台 CP + 12 台 Worker，另加 NAS 和备份设备。

**容量风险说明**：12 台 64-Core Worker 的名义 CPU 总量为 768 Core。要在节点故障、Kata 开销和 30% 余量条件下满足 500 Core requests，需要验证每节点可分配资源、集群分片约束和 N+1 故障场景。每个 Workload Cluster 独立调度，不能把三个集群的 CPU 简单相加后视作统一资源池。实际 Worker 数量应按每集群负载、可用区/故障域和 N+1 目标重新计算，可能需要增加节点。

### 4.3 管理节点规格

初始参考：3 台 Management Control Plane，每台 8 vCPU / 32 GiB；PostgreSQL、Vault、Portal 等关键服务应使用独立 HA 部署/托管服务或明确的故障域设计，不应无规划地全部挤在控制面节点。

### 4.4 Hybrid 放置原则

- A/B 集群主要承载本地租户，使用本地企业 NAS。
- C 集群主要承载云端租户，使用云端独立存储。
- 不建议云端租户将跨地域 NFS 作为在线主存储；VPN/WAN 抖动会直接影响文件 I/O 和工作负载。
- 通过加密复制/备份将必要数据从本地 NAS 复制到异地对象存储，或按业务 RPO/RTO 设计云端备份。
- 不要把同一个 Kubernetes Cluster 跨 WAN 拉伸。

## 5. 网络拓扑和地址规划

### 5.1 网络区域

1. Management VLAN：Portal、Keycloak、Vault、数据库、管理入口。
2. Kubernetes Node Network：Control Plane 与 Worker 节点通信。
3. Pod/Service Network：各集群独立 CIDR。
4. Storage Network：本地 NAS NFS 流量，与用户/外网流量分离。
5. Tenant Application/Egress Network：租户工作负载访问平台 Gateway 和外部 API。

### 5.2 示例 CIDR（部署前必须做冲突检查）

| 网络 | 示例地址 |
|---|---|
| Management VLAN | 10.10.0.0/24 |
| Workload A Node | 10.20.0.0/16 |
| Workload B Node | 10.30.0.0/16 |
| Workload C Node | 10.40.0.0/16 |
| NAS Network | 10.50.0.0/24 |
| Pod A | 10.120.0.0/16 |
| Pod B | 10.121.0.0/16 |
| Pod C | 10.122.0.0/16 |
| Service CIDR | 每集群分别规划、不重叠 |

### 5.3 防火墙原则

- 管理员通过 VPN/ZTNA 进入 Portal 与管理入口。
- 对外只暴露 WAF/Load Balancer 后的 HTTPS。
- Kubernetes API 6443、RKE2 Supervisor 9345 仅允许必要节点和管理网段访问。
- 节点间只开放所选 CNI、RKE2、存储和监控实际需要的端口。
- NFS 2049 只允许授权 Worker 节点访问 NAS。
- Harness 只允许访问内部 DNS、Tool Gateway、LLM Gateway 和明确批准的外部目的地。
- 禁止租户 Pod 访问其他租户 Pod、Kubernetes API、NAS 管理面、云实例元数据服务、数据库管理端口和 Vault 管理接口。
- Cilium Overlay、Native Routing、Geneve/VXLAN 等模式确定后，按对应官方文档配置精确防火墙规则；不要使用“节点间全部放行”的粗粒度规则。

## 6. NAS 与持久化设计

### 6.1 厂商候选

优先评估支持企业级 NFSv4.1、快照、配额、ACL、HA、审计和 CSI 集成的产品：
- NetApp ONTAP
- Dell PowerScale
- TrueNAS Enterprise（需验证规模、HA、支持和集成能力）

不能在未做 PoC 前断言任何特定 NAS/CSI 组合完全兼容。

### 6.2 容量

- 500 × 20 GiB = 10 TiB 逻辑租户容量。
- NAS 可用容量初始评估 20–25 TiB，但须根据 RAID/EC、快照、压缩、预留空间和增长率测算。
- 独立备份目标单独规划；可先按 20–30 TiB 作为容量讨论起点，最终按保留周期、变更率和 RPO 计算。
- 双链路/双交换机；本地 10GbE 起步，按吞吐和 IOPS 测试决定是否升级 25GbE。

### 6.3 隔离模型

优先使用 NAS CSI 动态卷，每租户独立 PVC/后端 Volume/Export 或服务端隔离子卷；不要让租户 Pod 挂载 NAS 根目录，也不要只靠目录名实现安全隔离。

需要验证：
- NFS 身份映射和 UID/GID 管理。
- root squash / root mapping。
- ACL 与 export policy。
- NFS Kerberos（如 krb5p）等安全选项是否可用。
- ReadWriteOnce/ReadWriteMany 语义及 NAS CSI 实现。
- 快照、克隆、恢复和配额。
- 节点故障后的挂载恢复。
- CSI 凭据仅由平台系统使用，不授予租户 Pod。

建议租户使用独立 Unix UID/GID，或由 CSI/NAS 为每租户分配独立身份；不要依赖同一个共享 UID 来隔离数据。

### 6.4 云端存储

Workload C 使用云端文件服务或独立云块/文件存储。NAS 与云端之间通过加密复制、对象存储备份或应用级导出实现灾备；不建议通过 WAN 长期挂载本地 NFS 作为云端主数据路径。

## 7. Kubernetes 与运行时安全

### 7.1 基线

- Kubernetes Restricted Pod Security Standards。
- 非 root、read-only root filesystem、drop ALL capabilities、禁止 privilege escalation。
- 禁止 privileged、hostPath、hostNetwork、hostPID、hostIPC、Docker/containerd socket 挂载。
- 默认不挂载 ServiceAccount Token。
- 对租户 Pod 设置 CPU、Memory、Ephemeral Storage 和 PVC Quota。
- 镜像由私有 Registry 提供，固定 digest，CI 扫描签名。
- 使用 seccomp RuntimeDefault；必要时增加 AppArmor/SELinux。
- 节点采用专用 Worker Pool 和最小化 OS。
- Kubernetes API RBAC 最小权限。
- 加密 Kubernetes Secrets at rest，并考虑外部 KMS/Vault 集成。
- 定期升级 RKE2、Cilium、Kata 和节点内核。

### 7.2 Kata Runtime 决策

Tools-only 降低了执行任意代码的需求，但 Tool Runtime、浏览器、文档解析器、插件和第三方工具仍可能处理不可信输入。建议：
- 先在 PoC 评估 Kata 与 Harness 镜像、存储、网络、监控和云实例硬件的兼容性。
- 若使用 Kata，确保 RuntimeClass Handler 正确安装，云端实例支持所需虚拟化能力。
- Kata 节点使用专用标签/污点，Pod 显式调度。
- 不支持嵌套虚拟化的云实例不能假设可运行 Kata。
- 对高风险工具，考虑独立 Tool Worker 沙箱，而不是把所有工具放在 Harness 主容器里。

## 8. 安全策略 YAML 基线

以下 YAML 是模板，需要根据实际 Namespace 标签、DNS 部署、Cilium 配置、StorageClass 和 Harness 镜像调试后再应用。

### 8.1 Namespace

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tenant-alice
  labels:
    platform.example.com/tenant: alice
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
```

### 8.2 ResourceQuota

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: tenant-quota
  namespace: tenant-alice
spec:
  hard:
    requests.cpu: "1"
    limits.cpu: "2"
    requests.memory: 2Gi
    limits.memory: 4Gi
    requests.storage: 20Gi
    persistentvolumeclaims: "1"
    pods: "3"
    services: "2"
    secrets: "10"
    configmaps: "10"
```

Storage request quota 不等同于 NAS 厂商后端配额；必须在 NAS/CSI 层再配置租户卷容量限制。

### 8.3 LimitRange

```yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: tenant-limits
  namespace: tenant-alice
spec:
  limits:
    - type: Container
      default:
        cpu: "2"
        memory: 4Gi
      defaultRequest:
        cpu: "1"
        memory: 2Gi
      max:
        cpu: "2"
        memory: 4Gi
```

### 8.4 Default Deny

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: tenant-default-deny
  namespace: tenant-alice
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
```

### 8.5 DNS + Tool/LLM Gateway 放行示例

假设 DNS Pod 位于 kube-system、Gateway 位于 platform-egress，Gateway 使用 TCP 8443：

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: tenant-allow-dns-and-gateway
  namespace: tenant-alice
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: platform-egress
      ports:
        - protocol: TCP
          port: 8443
```

必须根据实际 DNS Service/NodeLocal DNSCache 路径调整。NetworkPolicy 允许规则是累加的，需由策略引擎确保没有其他宽松策略覆盖租户边界。对 FQDN Egress 使用 CiliumNetworkPolicy，按确切域名和 TLS/SNI 策略配置；不要将任意 HTTPS 作为默认放行。

### 8.6 Harness Deployment 安全示例

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: harness
  namespace: tenant-alice
spec:
  replicas: 1
  selector:
    matchLabels:
      app: harness
  template:
    metadata:
      labels:
        app: harness
    spec:
      # kata 只有在对应节点安装并验证 RuntimeClass 后才启用
      runtimeClassName: kata
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        runAsGroup: 10001
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: harness
          image: registry.example.com/harness@sha256:REPLACE_WITH_VERIFIED_DIGEST
          ports:
            - name: http
              containerPort: 8080
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: "1"
              memory: 2Gi
            limits:
              cpu: "2"
              memory: 4Gi
          volumeMounts:
            - name: workspace
              mountPath: /workspace
            - name: tmp
              mountPath: /tmp
      volumes:
        - name: workspace
          persistentVolumeClaim:
            claimName: harness-workspace
        - name: tmp
          emptyDir:
            sizeLimit: 512Mi
```

注意：实际 Harness 可能需要额外可写目录、缓存或 session mount；需先通过只读根文件系统 PoC 找出最小写入路径。容器镜像路径、端口和数据目录都必须按真实 Harness 发行版确认。

## 9. Tools-only Tool Gateway

### 9.1 调用链

Harness → Tool Gateway → Authentication/Authorization → Schema Validation → Tool Worker/Business API → Audit。

Harness 不直接获取业务系统长期密钥；工具密钥由 Gateway/Worker 从 Vault 读取。

### 9.2 必须控制

- 身份来自 OIDC 或 Gateway 签发的短期、受众绑定 Token，不信任客户端自报 tenant_id。
- 每次调用检查主体、tenant、tool、资源归属和操作权限。
- 参数通过严格 JSON Schema 校验。
- 拒绝任意 URL、任意 HTTP 代理、Shell、动态代码、任意文件路径。
- 工具执行使用 allowlist、超时、并发/速率限制和输出大小限制。
- 对邮件发送、删除、审批、写数据库等敏感动作使用人工审批或二次确认。
- 工具 Worker 使用独立 ServiceAccount/网络策略/凭证，不与 Harness 共用权限。
- 审计记录 tenant_id、actor、tool、资源 ID、参数摘要、结果、时间和 trace ID；避免记录密码、API Key、完整敏感内容。
- Tool Gateway 不应成为任意内网访问代理；对每个工具定义固定目标和 API 方法。

## 10. LLM Gateway

所有租户统一访问 LLM Gateway，再由 Gateway 访问外部模型 Provider。

功能：
- 租户级虚拟 Key 或 Token 身份。
- 模型 allowlist。
- RPM/TPM 限流。
- Token/费用计量。
- 超时、熔断、有限重试。
- Provider 路由和故障切换。
- API Key 由 Vault/KMS 托管并定期轮换。
- 防止提示词、用户数据和密钥进入不必要的日志。

可评估 LiteLLM；上线前验证其版本、许可证、部署安全和多租户授权模型。不要因为使用 Gateway 就假设能自动获得可靠的租户隔离。

## 11. Go Tenant Controller 设计

推荐 Go + Kubebuilder/controller-runtime。全局 Management Plane 提供 API/任务调度，每个 Workload Cluster 部署本地 Cluster Agent；Agent 仅有本集群受限 RBAC 权限。

### 11.1 代码结构

```text
deepseek-tenant-controller/
├── cmd/
│   ├── manager/
│   └── cluster-agent/
├── api/v1alpha1/
│   ├── tenant_types.go
│   ├── tenantinstance_types.go
│   └── groupversion_info.go
├── internal/
│   ├── controller/
│   │   ├── tenant_controller.go
│   │   └── tenantinstance_controller.go
│   ├── provisioner/
│   │   ├── namespace.go
│   │   ├── storage.go
│   │   ├── quota.go
│   │   ├── network.go
│   │   ├── security.go
│   │   └── harness.go
│   ├── lifecycle/
│   │   ├── start.go
│   │   ├── stop.go
│   │   ├── restart.go
│   │   ├── upgrade.go
│   │   └── delete.go
│   ├── scheduler/cluster_selector.go
│   ├── security/
│   ├── storage/
│   ├── audit/
│   └── metrics/
├── config/
│   ├── crd/
│   ├── rbac/
│   └── samples/
├── charts/
│   └── harness/
├── test/
│   ├── unit/
│   ├── integration/
│   └── security/
├── Dockerfile
├── Makefile
└── go.mod
```

### 11.2 TenantInstance CRD 示例

```yaml
apiVersion: platform.example.com/v1alpha1
kind: TenantInstance
metadata:
  name: alice
  namespace: platform-system
spec:
  tenantID: alice
  clusterRef: workload-a
  runtime:
    image: registry.example.com/harness@sha256:REPLACE
    runtimeClassName: kata
  resources:
    cpuRequest: "1"
    cpuLimit: "2"
    memoryRequest: 2Gi
    memoryLimit: 4Gi
  storage:
    size: 20Gi
    storageClassName: enterprise-nas
  access:
    toolProfile: standard
    llmProfile: deepseek-default
  lifecycle:
    desiredState: Running
status:
  phase: Pending
  namespace: tenant-alice
  readyReplicas: 0
```

CRD 必须加入 OpenAPI schema、CEL validation（例如配额范围、合法 profile、合法 clusterRef），对不可变字段和删除保护明确规则。不要允许租户直接写任意镜像、RuntimeClass、Namespace 标签或网络规则；这些应由平台策略映射。

### 11.3 Reconcile 行为

控制器采用幂等 reconcile：
1. 读取 TenantInstance 和期望状态。
2. 校验主体、租户 ID、Cluster Placement、配额、策略 profile。
3. 通过受限 Cluster Agent 建立 Namespace 和安全标签。
4. 确保 RBAC、Pod Security、ResourceQuota、LimitRange。
5. 申请 PVC 并验证绑定和 NAS 配额。
6. 写入受控 Secret reference（不写明文到 CRD）。
7. 部署 Harness、Service 和入口路由。
8. 等待 readiness/health check。
9. 更新 status、condition、observedGeneration。
10. 失败时限速重试，记录可观测事件；不得在每次 reconcile 重复创建资源。

删除流程应先撤销入口/身份、停止实例、执行备份或保留期策略，再回收 PVC/卷。删除数据必须是显式且可审计的操作。

## 12. Portal 实施方案

### 12.1 技术选型

| 层 | 技术 |
|---|---|
| Frontend | Next.js + TypeScript |
| Backend | Go + Chi/Gin |
| Auth | Keycloak / OIDC |
| Metadata | PostgreSQL |
| Async Jobs | NATS |
| K8s API | Tenant Controller / Cluster Agent API |
| Metrics | Prometheus HTTP API |
| Logs | Loki API（租户过滤由后端强制实施） |
| Secrets | Vault API，只暴露引用与状态，不向普通 DevOps 返回明文 |

### 12.2 页面模块

- Dashboard：租户总数、运行/停止/失败数量、集群容量。
- Tenant Management：租户列表、详情、创建、停用、删除。
- Instance Management：启动、停止、重启、升级、版本回滚。
- Resource Management：CPU、Memory、Storage 配额与用量。
- Tool Management：工具目录、租户工具 Profile、审批规则。
- LLM Management：Provider Profile、租户额度、Token 和费用统计。
- Storage Management：卷容量、快照、备份和恢复任务状态。
- Cluster Management：集群健康、节点、容量和维护状态。
- Monitoring：租户级资源和应用健康。
- Audit：操作人、目标租户、动作、结果、时间、关联 Trace ID。

### 12.3 RBAC 角色

| 角色 | 能力 |
|---|---|
| Super Admin | 全局配置与紧急操作 |
| Platform Admin | 平台服务和集群配置 |
| DevOps | 租户部署、启停、升级、资源配置 |
| Security Admin | 安全策略、工具审批、密钥策略 |
| Tenant Admin | 管理自己所属租户 |
| Tenant User | 使用自己的 Harness |
| Auditor | 只读审计 |

DevOps 不应默认读取所有 Vault Secret 明文。敏感操作、跨租户操作、批量删除和密钥轮换应有额外审批和审计。

### 12.4 REST API 示例

- POST /api/v1/tenants
- GET /api/v1/tenants
- GET /api/v1/tenants/{id}
- POST /api/v1/tenants/{id}/start
- POST /api/v1/tenants/{id}/stop
- POST /api/v1/tenants/{id}/restart
- POST /api/v1/tenants/{id}/upgrade
- PATCH /api/v1/tenants/{id}/quota
- GET /api/v1/tenants/{id}/metrics
- GET /api/v1/tenants/{id}/logs
- GET /api/v1/clusters
- GET /api/v1/audit

所有写操作应幂等或带 idempotency key。长任务返回 job ID；Portal 通过轮询/SSE/WebSocket 获取任务状态。服务端根据认证主体解析租户上下文，不能信任客户端提交的 tenant_id。所有接口强制服务端授权。

### 12.5 PostgreSQL 核心实体

- users
- tenants
- clusters
- tenant_resources
- tenant_instances
- tenant_tool_profiles
- tenant_llm_profiles
- deployment_jobs
- storage_volumes
- audit_logs

所有租户业务查询都带 tenant scope；共享数据库可以采用 PostgreSQL Row-Level Security 作为纵深防御。Secrets 表只存 Vault path/version reference，不存明文。

## 13. GitOps 与仓库结构

首阶段选 Rancher Fleet + Helm，不并行部署 Fleet 和 Argo CD 作为两个竞争的 GitOps 控制器。

建议基础设施仓库：

```text
deepseek-platform-infra/
├── ansible/
│   ├── inventory/
│   ├── roles/
│   └── playbooks/
├── rke2/
│   ├── management/
│   ├── workload-a/
│   ├── workload-b/
│   └── workload-c/
├── fleet/
│   ├── cilium/
│   ├── kata/
│   ├── monitoring/
│   ├── storage/
│   └── security/
├── charts/
│   └── deepseek-harness/
├── tenant-profiles/
│   ├── standard/
│   ├── restricted/
│   └── premium/
└── policies/
    ├── network/
    ├── pod-security/
    ├── quota/
    └── rbac/
```

流水线：
Git Commit → CI Lint/Test → 镜像构建与扫描 → 镜像签名 → Helm/Kubernetes Schema Validation → Fleet 部署 → 集群健康检查。

生产镜像固定 tag 和 digest，禁止 latest。密钥不得放入 Git；如需 GitOps Secret 管理，使用 SOPS/External Secrets/Vault 等成熟方案并锁定密钥访问权限。

## 14. 监控、日志和审计

Prometheus/Grafana：
- CPU request/usage/throttling
- Memory working set/OOM
- PVC 使用率与 IOPS/延迟（NAS 指标）
- Pod Ready/Restart
- Provisioning 成功率、失败原因和时长
- Tool Gateway 请求数、延迟、错误率
- LLM 请求、Token、费用和限流
- Cluster Node/Control Plane 健康

Loki：
- 按 tenant_id、cluster、namespace 组织日志。
- 通过后端认证和授权过滤日志查询，不把 Loki 管理凭证给用户。
- 避免记录 API Key、凭证、完整敏感文件内容和不必要的提示词正文。

审计：
- 认证/授权结果。
- 租户创建、停止、升级、删除。
- 配额变更。
- 工具调用和审批。
- 模型调用计量。
- Secrets 读取/轮换事件（记录元数据，不记录 secret 内容）。

## 15. 实施阶段

以下是团队资源充足、硬件与网络准备顺利时的目标计划，不是承诺工期。

| 阶段 | 目标 | 主要交付 |
|---|---|---|
| 1 | 基础设施 PoC | RKE2、Cilium、NAS CSI、Kata 兼容性 |
| 2 | Runtime PoC | Harness 镜像、目录持久化、Tools-only |
| 3 | 安全基线 | PSS、RBAC、NetworkPolicy、Tool Gateway |
| 4 | Controller | CRD、Cluster Agent、Provisioning |
| 5 | Portal | OIDC、租户、生命周期、审计 |
| 6 | 可观测与灾备 | Metrics、Logs、备份恢复 |
| 7 | 压测与渗透 | 500 实例、并发、租户隔离、故障演练 |
| 8 | 灰度 | 20 → 100 → 250 → 500 租户 |

## 16. 生产验收标准

上线前必须通过：

1. Alice 无法读取 Bob 的 Workspace、Session、配置和 NAS Volume。
2. Tenant Pod 无法访问其他租户 Pod、Kubernetes API、NAS 管理网、云实例元数据和数据库管理端口。
3. Harness 没有 Kubernetes ServiceAccount Token 和集群管理权限。
4. 无权限工具调用被 Gateway 拒绝；跨租户资源 ID 不可访问。
5. 任意 URL、Shell、动态代码和未经批准的工具调用被拒绝。
6. API Key 不出现在 Pod 日志、Portal、CRD、Git 或审计记录中。
7. ResourceQuota 和 NAS 后端配额都能限制用量。
8. 单 Worker 故障、单控制面故障和集群维护演练符合目标可用性。
9. 指定租户能够按目标 RPO/RTO 完成备份恢复。
10. 20、100、250、500 租户规模下分别完成创建/启动/运行/工具调用压测。
11. Portal 的每个敏感操作有授权检查、幂等保护和审计记录。
12. 进行独立租户隔离渗透测试和依赖镜像漏洞扫描。

## 17. 需要在进入采购和生产实施前冻结的参数

以下仍是开放决策，不能假设已确定：

- 本地机房与云厂商/区域、可用区、网络互联方式。
- 每租户实际并发、活跃率、工具调用速率和文件 I/O 模式。
- Harness 的准确项目版本、启动参数、持久化路径、端口、工具插件机制和健康检查接口。
- NAS 厂商、型号、CSI Driver、协议、权限映射、快照与备份能力。
- 云端集群是否支持 Kata 所需的虚拟化能力。
- 期望 SLA、RPO、RTO、备份保留周期。
- DeepSeek API 的账户/组织、区域、数据处理条款、费用预算与模型可用性。
- 租户是否允许上传敏感数据，以及对应的数据保留/删除要求。

## 18. 推荐下一步

按顺序推进：
1. 检查当前 dsh-multi-platform 仓库内容并确定现有代码/架构是否已有约束。
2. 创建 infra PoC：RKE2 + Cilium + NAS CSI。
3. 制作 Harness Runtime 镜像并验证 Tools-only 能力和数据目录。
4. 建立 Tenant Helm Chart 和安全策略测试。
5. 开发 Go Controller / Cluster Agent。
6. 开发 Portal 和 Tool/LLM Gateway。
7. 完成压测、渗透测试、备份恢复与灰度上线。

**架构状态：Draft。** 所有版本号、镜像、CSI、RuntimeClass、API、安装参数都应在实现阶段固定为经过测试的版本；本文示例不能直接作为未经验证的生产配置执行。
