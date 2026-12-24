# Implementation Bootstrap

This branch starts the P0 implementation for `dsh-multi-platform`.

## Scope in this change

- Ansible inventory and RKE2 bootstrap playbook skeleton.
- RKE2 server/agent configuration templates.
- A tenant Harness Helm chart with baseline resource, storage and network controls.
- Helm lint CI.
- No live infrastructure is changed by this commit. The playbook is an operator-run artifact and requires a reviewed inventory, pinned RKE2 version, encrypted secrets and environment-specific values.

## Repository layout

```text
docs/architecture/                 Architecture baseline
implementation/                    Delivery notes and runbooks
infra/ansible/                     Host preparation and RKE2 bootstrap
charts/tenant-harness/              Tenant workload chart
.github/workflows/                 CI validation
```

## P0 execution order

1. Confirm cloud provider/region, on-prem subnets, node IPs, DNS, load-balancer VIPs, firewall and non-overlapping Pod/Service CIDRs.
2. Build a disposable lab with 3 RKE2 server nodes and at least 2 workers. Do not bootstrap production clusters before validating restore and upgrade.
3. Copy `infra/ansible/inventory/hosts.example.yml` to a private inventory file. Never commit host secrets or production addresses.
4. Pin an approved RKE2 version in inventory/group vars. Store `rke2_token` using Ansible Vault or an external secret manager.
5. For every independent cluster, mark exactly one first server with `rke2_bootstrap: true`; all joining server nodes must set `rke2_bootstrap: false` and `rke2_server_url` to that cluster's stable HTTPS supervisor endpoint.
6. Review the playbook and run syntax checks, then run against the lab only. Start each cluster's bootstrap server before its joining servers and agents.
7. Verify Cilium is Ready, DNS works, and baseline NetworkPolicy tests pass.
8. Validate the tenant chart using the actual Harness image, its writable paths, port and health endpoint.
9. Create tenant Namespaces through the platform controller with the Restricted Pod Security labels before installing the chart. The chart intentionally does not create or own Namespace objects.
10. Run two-tenant isolation tests before any 20-user pilot.

## RKE2/Cilium notes

The playbook selects the RKE2-integrated Cilium CNI at cluster creation. RKE2 documents Cilium as a bundled CNI; do not switch the primary CNI or Pod/Service CIDRs after cluster initialization. A cluster configured with `cni: none` remains NotReady until a CNI is installed. We intentionally avoid kube-proxy replacement and advanced datapath tuning in the first PoC.

References:
- https://docs.rke2.io/install/network_options/
- https://docs.rke2.io/reference/server_config
- https://docs.cilium.io/

## Safety gates before production

- Replace every example CIDR and DNS name with approved values.
- Pin RKE2 version and validate installer provenance/checksum according to your supply-chain policy.
- Put the RKE2 token in Ansible Vault; never use the sample value.
- Confirm HA API endpoint and L4 load balancer health checks.
- Confirm the NAS CSI driver and backend ACL/quota behavior with a dedicated test tenant.
- Confirm whether Kata is supported on every target node type. The chart defaults to no RuntimeClass until the runtime PoC passes.
- Configure real image digest, ingress, TLS, storage class and monitoring before production.
- Verify the Gateway-side ingress policy separately; the tenant chart only governs tenant egress.
- Test cross-tenant filesystem, network, identity and API access explicitly.

## Commands

From `infra/ansible`:

```bash
ansible-inventory -i inventory/hosts.example.yml --graph
ansible-playbook -i inventory/hosts.example.yml playbooks/rke2.yml --syntax-check
ansible-playbook -i inventory/hosts.example.yml playbooks/rke2.yml --check --diff
```

The example inventory is intentionally incomplete and should fail preflight until the operator supplies the required values. Do not bypass those assertions for a production rollout.
