# Talos

Machine configuration for the three control-plane nodes
(kharkiv, dnipro, vinnytsia), rendered with Talos config documents
and patched per node. Recipes live in [`mise.toml`](mise.toml); bootstrap
entry point is [`../bootstrap/`](../bootstrap/README.md).

- `cluster.yaml.j2` — base configuration applied to every node:
  legacy `MachineConfig` documents plus the shared v1alpha1 documents
  (network, kernel modules, sysctls, kubelet).
- `controlplane.yaml.j2` — control-plane role layer: CA keys,
  aggregatorCA, etcd and serviceAccount in the legacy document, plus
  the control-plane-only v1alpha1 documents (apiserver, scheduler,
  CCM-disabled components).
- `nodes/controlplane/<node>.yaml.j2` — per-node patch: machine type,
  install disk, hostname, Miroir storage and GPU labels (all nodes),
  data volume.
- `version.yaml` — `talos_version` / `k8s_version` pins (Renovate
  annotated), templated into the installer and component images at
  render time.
- `schematic.yaml` — Image Factory schematic (extensions, kernel
  args); its schematic ID is resolved live at render time and
  templated into the installer image reference in `cluster.yaml.j2`.
- `mise.toml` — `render-config`, `validate`, `apply-node`/`apply-cluster`,
  `gen-schematic-id`, `download-image`,
  `upgrade-node`/`upgrade-k8s`, `reset-node`/`reset-cluster`.

## Rendering

```sh
mise run //talos:render-config <node>   # full machine config to stdout
```

`render-config` selects the role layer by node file location
(`nodes/controlplane/` by default, `nodes/workers/` when present),
resolves `schematic.yaml` to its schematic ID against the Image
Factory, renders the cluster, role and node templates through
`mise run //:template` (minijinja with `schematic`, `talos_version` and
`k8s_version` as variables, then `op inject`), and combines them with
`talosctl machineconfig patch`. Passing a secrets bundle as a second
argument (`render-config <node> <secrets.yaml>`) renders with that
bundle instead of `op inject`; `validate` uses this to check every node
without 1Password access.
All secrets are `op://` references into
the `talos-root` vault (`home-ops` item) and are only resolved at
render/apply time — nothing secret is committed.

Node specifics:

| Node | Install disk | Data disk (`miroir-data`) |
| --- | --- | --- |
| dnipro | CT1000MX500SSD1 | SPCC M.2 PCIe SSD, 920GiB |
| kharkiv | CT1000MX500SSD1 | KXG60ZNV512G KIOXIA, 476GiB |
| vinnytsia | SHGS31-1000GS-2 | KXG60ZNV512G KIOXIA, 476GiB |

All nodes share the EPHEMERAL (300GiB system-disk) and `miroir-sda`
volumes from the base template, and the `10.2.0.0/24` node subnet.
The Kubernetes API endpoint is the Cilium LoadBalancer IP
`10.2.1.150` (the `kube-system/kube-api` Service, BGP-advertised to
UniFi), not a Talos VIP; KubePrism on `127.0.0.1:7445` serves kubelet
and static pods locally.

## UPS shutdown

`cluster.yaml.j2` configures the `nut-client` extension service: each node
monitors lviv's NUT server (`BackUps@10.2.0.10`) as a secondary and runs
`/sbin/poweroff` on a critical UPS event. Credentials are
`op://home-cluster/nut/{username,password}`; the matching `[talos]` user in
lviv's `/etc/nut/upsd.users` is managed by `ansible/lviv`.

## Versions

Versions are pinned in `version.yaml` (`talos_version`,
`k8s_version` — Renovate annotated) and templated into the installer
and component images at render time; this runbook deliberately does
not restate them.

- `schematic.yaml` is resolved live: editing it needs no manual ID
  update in `cluster.yaml.j2`. `mise run //talos:gen-schematic-id` prints the
  currently resolved ID (e.g. to compare against a node's installer
  image).
- Keep `talosctl`/`kubectl` in `.mise/config.toml` in step with the pinned
  versions; upgrades roll out node by node via tuppr
  (`system-upgrade` namespace), not by applying configs by hand.

## Commands

```sh
mise run //talos:render-config <node>   # render a node's full machine config
mise run //talos:validate  # validate every node config with throwaway secrets
mise run //talos:apply-node <node>      # render and apply (talosctl apply-config)
mise run //talos:apply-cluster          # apply to all nodes, one at a time
mise run //talos:upgrade-node <node>    # upgrade Talos using the node's image
mise run //talos:upgrade-k8s <version>  # upgrade Kubernetes on the cluster
mise run //talos:download-image <version> # metal ISO from Image Factory (live schematic)
mise run //talos:gen-schematic-id       # resolved schematic ID for schematic.yaml
```

Preview before applying: render and dry-run against a node, e.g.
`talosctl -n <node> apply-config --dry-run -f <(mise run //talos:render-config <node>)`.

On Windows, `apply-node`/`render-config` break (process substitution
with the Windows `talosctl`); render with `minijinja-cli | op inject` to
a temp file instead. Use bare node hostnames (`kharkiv`, `dnipro`,
`vinnytsia`) for `talosctl` endpoints; the FQDN is not in the apid
certificate.
