set lazy
set positional-arguments
set quiet
set script-interpreter := ['bash', '-euo', 'pipefail']
set shell := ['bash', '-euo', 'pipefail', '-c']

kubernetes_dir := justfile_dir() + '/kubernetes'
talos_dir := kubernetes_dir + '/talos'
controller := `talosctl config info --output json | jq --raw-output '.endpoints[]' | shuf -n 1`
nodes := `talosctl config info -o yaml | yq -e '.nodes | join (",")'`

[private]
[script]
default:
    just -l talos

[doc('Apply Talos config to a node')]
[script]
apply-node node *args:
    just log info "Applying Talos machineconfig" "node" "{{ node }}";
    just talos render-config "{{ node }}" | talosctl -n "{{ node }}" apply-config -f /dev/stdin {{ args }}

[doc('Apply Talos config to all nodes in the cluster')]
[script]
apply-cluster *args:
    kubectl get nodes --no-headers | while read -r node _; do
      just talos apply-node ${node} {{ args }}
    done

[doc('Validate every node config with a generated secrets bundle')]
[script]
validate:
    secrets="$(mktemp)"
    trap 'rm -f "${secrets}"' EXIT
    talosctl gen secrets --force -o "${secrets}"
    for node_file in "{{ talos_dir }}"/nodes/*/*.yaml.j2; do
        node="$(basename "${node_file}" .yaml.j2)"
        just talos render-config "${node}" "${secrets}" | talosctl validate --strict --mode metal --config /dev/stdin
    done

[private]
[script]
render-config-with-secrets node secrets:
    tmp="$(mktemp -d)"
    trap 'rm -rf "${tmp}"' EXIT
    role="controlplane"
    if [[ -f "{{ talos_dir }}/nodes/workers/{{ node }}.yaml.j2" ]]; then
        role="workers"
    fi
    yq -o=json '.' "{{ secrets }}" > "${tmp}/secrets.json"
    minijinja-cli "{{ talos_dir }}/cluster.yaml.j2" \
        -D "schematic=$(just talos schematic-id)" \
        -D "talos_version=$(just talos talos-version)" \
        -D "k8s_version=$(just talos k8s-version)" > "${tmp}/cluster.yaml"
    minijinja-cli "{{ talos_dir }}/${role}.yaml.j2" \
        -D "k8s_version=$(just talos k8s-version)" > "${tmp}/${role}.yaml"
    minijinja-cli "{{ talos_dir }}/nodes/${role}/{{ node }}.yaml.j2" > "${tmp}/node.yaml"
    # op:// references are placeholders for the real 1Password values, which
    # talosctl can't decode. Swap them for the throwaway bundle before merging,
    # since machineconfig patch decodes the documents.
    python3 - "${tmp}/secrets.json" "${tmp}/cluster.yaml" "${tmp}/${role}.yaml" "${tmp}/node.yaml" <<'PY'
    import json
    import sys

    secrets = json.load(open(sys.argv[1]))
    values = {
        "op://talos-root/home-ops/MACHINE_CA_CRT": secrets["certs"]["os"]["crt"],
        "op://talos-root/home-ops/MACHINE_CA_KEY": secrets["certs"]["os"]["key"],
        "op://talos-root/home-ops/MACHINE_TOKEN": secrets["trustdinfo"]["token"],
        "op://talos-root/home-ops/CLUSTER_CA_CRT": secrets["certs"]["k8s"]["crt"],
        "op://talos-root/home-ops/CLUSTER_CA_KEY": secrets["certs"]["k8s"]["key"],
        "op://talos-root/home-ops/CLUSTER_TOKEN": secrets["secrets"]["bootstraptoken"],
        "op://talos-root/home-ops/CLUSTER_AGGREGATORCA_CRT": secrets["certs"]["k8saggregator"]["crt"],
        "op://talos-root/home-ops/CLUSTER_AGGREGATORCA_KEY": secrets["certs"]["k8saggregator"]["key"],
        "op://talos-root/home-ops/CLUSTER_ETCD_CA_CRT": secrets["certs"]["etcd"]["crt"],
        "op://talos-root/home-ops/CLUSTER_ETCD_CA_KEY": secrets["certs"]["etcd"]["key"],
        "op://talos-root/home-ops/CLUSTER_SERVICEACCOUNT_KEY": secrets["certs"]["k8sserviceaccount"]["key"],
        "op://talos-root/home-ops/CLUSTER_ID": secrets["cluster"]["id"],
        "op://talos-root/home-ops/CLUSTER_SECRET": secrets["cluster"]["secret"],
        "op://talos-root/home-ops/CLUSTER_SECRETBOX_KEY3": secrets["secrets"]["secretboxencryptionsecret"],
    }
    for path in sys.argv[2:]:
        text = open(path).read()
        for ref, value in values.items():
            text = text.replace(ref, value)
        open(path, "w").write(text)
    PY
    talosctl machineconfig patch "${tmp}/cluster.yaml" \
        -p @"${tmp}/${role}.yaml" \
        -p @"${tmp}/node.yaml"

[doc('Generate schematic ID from Talos schematic')]
[script]
gen-schematic-id:
    just talos schematic-id

[private]
[script]
schematic-id:
    curl -sX POST --data-binary "@{{ talos_dir }}/schematic.yaml" "https://factory.talos.dev/schematics" | jq -r '.id'

[doc('Render Talos config for a node')]
[script]
render-config node secrets="":
    if [[ -n "{{ secrets }}" ]]; then
        just talos render-config-with-secrets "{{ node }}" "{{ secrets }}"
        exit 0
    fi
    export TALOS_VERSION="$(just talos talos-version)"
    export K8S_VERSION="$(just talos k8s-version)"
    export SCHEMATIC="$(just talos schematic-id)"
    role="controlplane"
    if [[ -f "{{ talos_dir }}/nodes/workers/{{ node }}.yaml.j2" ]]; then
        role="workers"
    fi
    talosctl machineconfig patch <(just template "{{ talos_dir }}/cluster.yaml.j2" -D "schematic=${SCHEMATIC}" -D "talos_version=${TALOS_VERSION}" -D "k8s_version=${K8S_VERSION}") \
        -p @<(just template "{{ talos_dir }}/${role}.yaml.j2" -D "talos_version=${TALOS_VERSION}" -D "k8s_version=${K8S_VERSION}") \
        -p @<(just template "{{ talos_dir }}/nodes/${role}/{{ node }}.yaml.j2")

[doc('Reboot a node')]
[script]
reboot-node node:
    gum confirm "Reboot node {{ node }}?" &&
      talosctl -n {{ node }} reboot -m powercycle || exit 0

[doc('Reset a node')]
[script]
reset-node node mode="reboot":
    gum confirm "Reset node {{ node }}?" &&
      talosctl -n "{{ node }}" reset --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --system-labels-to-wipe u-local-hostpath --system-labels-to-wipe r-csi-data --system-labels-to-wipe r-miroir-sda --graceful=true {{ if mode == "reboot" { "--reboot" } else { "" } }} || exit 0

[doc('Reset all nodes in the cluster')]
[script]
reset-cluster mode="reboot":
    just talos reset-node {{ nodes }} {{ mode }};\

[doc('Upgrade Kubernetes version on the cluster')]
[script]
upgrade-k8s version:
    talosctl -n "{{ controller }}" upgrade-k8s --to {{ version }}

[doc('Upgrade Talos version on a node')]
[script]
upgrade-node node:
    talosctl -n "{{ node }}" upgrade -i "$(just talos machine-image {{ node }})" -m powercycle --timeout=10m

[doc('Download Talos machine image')]
[script]
download-image version:
    schematic="$(just talos schematic-id)"
    gum spin --title "Downloading Talos {{ version }} ..." --
    curl -sfL --remove-on-error --retry 5 --retry-delay 5 --retry-all-errors
        -o "{{ talos_dir }}/talos-{{ version }}-${schematic:0:8}.iso"
        "https://factory.talos.dev/image/${schematic}/{{ version }}/metal-amd64.iso"
    just log info "Downloaded Talos" version "{{ version }}" schematic "$schematic"

[doc('Fetch Talos version from configuration')]
[private]
[script]
talos-version:
    yq -r '.talos_version' "{{ talos_dir }}/version.yaml"

[doc('Fetch Kubernetes version from configuration')]
[private]
[script]
k8s-version:
    yq -r '.k8s_version' "{{ talos_dir }}/version.yaml"

[doc('Get the machine image for a given node')]
[private]
[script]
machine-image node:
    talosctl --nodes {{ node }} get machineconfig -o yaml | yq -e 'select(.metadata.id == "v1alpha1") | .spec' | yq -e 'select(.kind == "UnattendedInstallConfig") | .installer.image'
