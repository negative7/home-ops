set lazy
set positional-arguments
set quiet
set script-interpreter := ['bash', '-euo', 'pipefail']
set shell := ['bash', '-euo', 'pipefail', '-c']

kubernetes_dir := justfile_dir() + '/kubernetes'
bootstrap_dir := kubernetes_dir + '/bootstrap'
controller := `talosctl config info -o yaml | yq -r -e '.endpoints[0]'`
nodes := `talosctl config info -o yaml | yq -r -e '.nodes | join (" ")'`

[private]
[script]
default:
    just -l k8s-bootstrap

[doc('Bootstrap Cluster')]
[script]
cluster: talos kubernetes (kubeconfig "node") resources crds apps kubeconfig

[private]
[script]
talos:
    just log info "Running stage..." "stage" "$(basename "$0")"
    for n in {{ nodes }}; do
      if ! op=$(just talos::apply-node "$n" --insecure 2>&1); then
        if [[ "$op" == *"certificate required"* ]]; then
          just log info "Talos already configured, skipping apply of config" "stage" "$(basename "$0")" "node" "$n"
          continue
        fi
        just log fatal "Failed to apply Talos configuration" "stage" "$(basename "$0")" "node" "$n" "output" "$op"
      fi
    done

[private]
[script]
kubernetes:
    just log info "Running stage..." "stage" "$(basename "$0")"
    until op=$(talosctl -n "{{ controller }}" bootstrap 2>&1 || true) && [[ "$op" == *"AlreadyExists"* ]]; do
      just log info "Kubernetes bootstrap in progress. Retrying in 5 seconds..." "stage" "$(basename "$0")"
      sleep 5
    done

[private]
[script]
kubeconfig lb="cilium":
    just log info "Running stage..." "stage" "$(basename "$0")"
    if ! talosctl kubeconfig -n "{{ controller }}" -f --force-context-name home-ops {{ justfile_dir() }}; then
      just log fatal "Failed to fetch kubeconfig" "stage" "$(basename "$0")"
    fi
    if [[ "{{ lb }}" != "cilium" ]]; then
      if ! kubectl config set-cluster home-ops --server "https://{{ controller }}:6443"; then
        just log fatal "Failed to set kubectl cluster server address" "stage" "$(basename "$0")"
      fi
    fi

# Wait until every apiserver answers /readyz. Helm and kubectl calls after this stage are not retried.
[private]
[script]
api-ready:
    just log info "Running stage..." "stage" "$(basename "$0")"
    for n in {{ nodes }}; do
      until [[ "$(curl -ks -o /dev/null -w '%{http_code}' --connect-timeout 2 "https://${n}:6443/readyz")" == "200" ]]; do
        just log info "Waiting for kube-apiserver. Retrying in 5 seconds..." "stage" "$(basename "$0")" "node" "$n"
        sleep 5
      done
    done

# Wait until every node registers as Ready=False. They only become Ready=True once the CNI is healthy.
[private]
[script]
nodes-ready:
    just log info "Running stage..." "stage" "$(basename "$0")"
    if ! kubectl wait nodes --for=condition=Ready=True --all --timeout=10s &>/dev/null; then
      until kubectl wait nodes --for=condition=Ready=False --all --timeout=10s &>/dev/null; do
        just log info "Nodes not available, waiting for nodes to be available. Retrying in 5 seconds..." "stage" "$(basename "$0")"
        sleep 5
      done
    fi

[private]
[script]
resources: api-ready nodes-ready
    just log info "Running stage..." "stage" "$(basename "$0")"
    if ! kustomize build "{{ bootstrap_dir }}/kustomize" | just template - | kubectl apply --server-side --force-conflicts -f -; then
      just log fatal "Failed to apply resources" "stage" "$(basename "$0")"
    fi;

[private]
[script]
crds: api-ready nodes-ready
    just log info "Running stage..." "stage" "$(basename "$0")"
    if ! helmfile -f "{{ bootstrap_dir }}/helmfile.d/00-crds.yaml" template -q | yq ea -e 'select(.kind == "CustomResourceDefinition")' | kubectl apply --server-side --field-manager bootstrap --force-conflicts -f -; then
      just log fatal "Failed to apply crds" "stage" "$(basename "$0")"
    fi;

[private]
[script]
apps:
    just log info "Running stage..." "stage" "$(basename "$0")"
    if ! helmfile -f "{{ bootstrap_dir }}/helmfile.d/01-apps.yaml" sync --hide-notes; then
      just log fatal "Failed to sync helmfile" "stage" "$(basename "$0")"
    fi
