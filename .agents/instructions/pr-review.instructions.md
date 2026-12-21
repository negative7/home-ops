# Home-ops PR review conventions

## Scope

This file is the general review procedure for this repository. It applies
to human reviewers, coding agents, and CI review agents. Automated reviews
run through Kritika: it reads `.kritika.yaml`, the skills it scopes, and the
`context` files, and runs commands in a sandboxed runner with the tools
`.kritika.yaml` declares.

`.agents/skills/reviewing-pull-requests/SKILL.md` holds the detailed
review procedure (Renovate updates, rendered evidence with `flate`,
registry reads with `crane`, upstream verification). This file holds the
policy that procedure must respect.

## Repository policy

This is a Flux GitOps repository for a Talos Linux Kubernetes cluster,
plus two Docker hosts and their Ansible bootstrap:

- Applications live under `kubernetes/apps/<namespace>/<app>/` as a
  `ks.yaml` Flux Kustomization plus an `app/` directory (HelmRelease,
  `kustomization.yaml`, ExternalSecrets). Shared pieces live under
  `kubernetes/components/`.
- `docker/<host>/NN-<stack>/docker-compose.yaml` is deployed by doco-cd;
  `ansible/<host>/` bootstraps the same hosts.
- `kubernetes/talos/` holds the Talos machine configuration.
- Follow the repository's YAML conventions: 2-space indent, `---`
  document start, a schema comment where one applies.

Do not flag an explicitly intentional pattern as a concern or an "for
awareness" note. A documented convention is not a finding.

## Secrets

- All secrets come from 1Password through ExternalSecrets
  (`ClusterSecretStore` `onepassword`) or doco-cd external secrets. Any
  plaintext credential, token, or private key in a diff is a blocker.
- Judge ExternalSecret key names and mappings from the manifests; the
  secret values are not in the repository.
- Never ask for a secret's value to be pasted into a review.

## Images and versions

- Container image tags should include digests (`tag@sha256:…`) for
  reproducibility. An OCI Helm chart is pinned by its OCIRepository
  `ref.tag`, not by a container-style digest; do not flag that as missing
  image pinning.
- Talos and Kubernetes versions are managed through tuppr upgrade CRs; keep
  `talosctl`/`kubectl` in `.mise/config.toml` in step.

## Safety-sensitive areas

Treat changes here as data-safety or availability risks, not ordinary
version bumps:

- Talos upgrades and reboots: all three nodes are control planes; a
  reboot affects etcd quorum and DRBD replication.
- Miroir/DRBD storage, Kopiur backups, the shared CloudNativePG `postgres`
  cluster, and Garage S3 (backup target).
- Cilium, Flux, external-secrets, 1Password Connect, cert-manager, Envoy
  Gateway, Kanidm/kaniop, tuppr.
- Anything that drops or rewrites a PersistentVolumeClaim or a database.

## Findings

Each finding names the changed line, the affected consumer or path, the
concrete failure mode, and the supporting rendered or upstream evidence.
For uncertain evidence, report Unknown / needs verification instead of
asserting a failure or a successful test. A breaking change with no
affected consumer in this repository is a brief observation, not an
invented blocker.
