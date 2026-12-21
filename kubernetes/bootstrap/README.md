# Bootstrap

This directory takes newly installed Talos nodes to a cluster that Flux
manages. One command runs the full process, and you do not use this
directory again until the next rebuild:

```sh
just k8s-bootstrap cluster
```

After the command completes, Flux reconciles
[`kubernetes/apps/`](../apps/). The bootstrap stages live in
[`mod.just`](mod.just); this README is the map, the recipes are the
source of truth.

- `helmfile.d/00-crds.yaml` — CRD-only releases, templated and applied
  before any app that needs the CRDs.
- `helmfile.d/01-apps.yaml` — releases installed directly by Helmfile:
  Cilium, CoreDNS, cert-manager, external-secrets, onepassword-connect,
  flux-operator, flux-instance.
- `helmfile.d/default.yaml` + `templates/` — chart URL/version and
  values are read from each app's own `ocirepository.yaml` and
  `helmrelease.yaml` under `kubernetes/apps/`, so bootstrap can never
  drift from the GitOps definitions.
- `mod.just` — the `cluster` pipeline and its private stages.

## Prerequisites

- Tools on PATH via mise (`mise install`): `just`, `talosctl`, `kubectl`,
  `helm`, `helmfile`, `kustomize`, `yq`, `jq`, `gum`, `minijinja-cli` and
  the 1Password CLI (`op`).
- Signed in to 1Password (`op`): bootstrap secrets are `op://` references
  resolved through the template recipe at apply time.
- A valid `talosconfig` at the repository root (gitignored). The Talos
  machine configuration lives in [`../talos/`](../talos/README.md).

## Stages

`just k8s-bootstrap cluster` runs, in order:

1. `talos` — render and apply the machine configuration to every node
   with `--insecure`. Nodes that answer `certificate required` already
   carry a configuration and are skipped.
2. `kubernetes` — bootstrap etcd on the controller, retrying until the
   API server reports `AlreadyExists`.
3. `kubeconfig "node"` — fetch a kubeconfig pointed directly at the
   controller, because the Cilium load-balanced API endpoint does not
   exist yet.
4. Readiness — wait until the nodes register (they only become `Ready`
   once the CNI is healthy).
5. `resources` — apply the pre-Flux manifests (the 1Password Connect
   secrets in the `external-secrets` namespace).
6. `crds` — render `00-crds.yaml` and apply only the
   `CustomResourceDefinition` documents.
7. `apps` — `helmfile sync` the `01-apps.yaml` releases in dependency
   order (`flux-instance` last, and without waiting on it).
8. `kubeconfig` — fetch the kubeconfig again, this time through the
   Cilium load-balanced API endpoint.

Namespaces for the bootstrap releases are created by Helm itself; the
remaining namespaces are created by Flux from each namespace directory's
`namespace.yaml` during the first sync.

## Notes

- There is deliberately no separate namespace-precreation stage:
  bootstrap components carry their own `Namespace` objects.
- On Windows, `apply-node` / `render-config` in the talos module break
  (process substitution with the Windows `talosctl`). Render configs
  manually with `minijinja-cli | op inject` into temp files instead, or
  run bootstrap from Linux.
- Re-running `cluster` against a healthy cluster is safe but pointless:
  stages are idempotent, yet the Talos stage will try to re-apply
  configurations to running nodes. Prefer Flux for day-to-day changes.
