# agentgateway + CLIProxyAPI

`agentgateway` (Gateway API native, controller + CRDs) replaces the
LiteLLM proxy and MCP gateway. It exposes two listeners on the ClusterIP
Service `agentgateway.ai:8080` (LLM, OpenAI-compatible) and `:8081` (MCP,
streamable HTTP). `litellm.negative7.com` is kept as an HTTPRoute alias on
`envoy-internal` so existing clients keep working.

`cliproxyapi` fronts the OpenCode Go subscription at
`https://opencode.ai/inference/go/openai/v1`. Its config maps client
aliases such as `opencode-go/kimi-k3` to upstream model IDs. Other models
(Neuralwatt, OpenRouter, the workstation llama-swap models) are defined as
`AgentgatewayModel` resources in `config/models/upstream.yaml`.
ChatGPT/OpenAI models were deliberately dropped; the OpenRouter embedding
model for memini is retained.

## 1Password items to create before merging

All items live in the `home-cluster` vault and use the ClusterSecretStore
`onepassword-connect`. Every item below has a `credential` property unless
stated otherwise:

- `Agent Gateway - CLIProxyAPI` — key agentgateway sends to cliproxyapi;
  also the value cliproxyapi accepts in `access.api-keys`.
- `Agent Gateway - Memini` — memini gateway key (also mounted as `key`).
- `Agent Gateway - Securo` — Securo gateway key (also mounted as `key`).
- `Agent Gateway - Workstation` — Claude Code / Codex; copy the value
  into the local client config.
- `Agent Gateway - Claude Desktop` — copy the value into the local config.
- `opencode` — property `api_key`; OpenCode Go subscription key.

Existing items are reused for upstream credentials: `litellm`
(`NEURALWATT_API_KEY`, `OPENROUTER_API_KEY`), `context7`, `actual`,
`home-assistant`, `securo`, `unifi_controller`. The old `litellm` item is
no longer needed once PR 2 removes LiteLLM.

## OpenCode Go model IDs

The aliases in `cliproxyapi/app/externalsecret.yaml` and
`agentgateway/config/models/opencode-go.yaml` must match the current
OpenCode Go catalog. After deployment, check with:

```sh
kubectl -n ai port-forward svc/cliproxyapi 18317:8317
curl -s http://127.0.0.1:18317/v1/models \
  -H "Authorization: Bearer $CLIPROXY_API_KEY"
```

To add another model, add the upstream name/alias pair to the CLIProxyAPI
config and an `AgentgatewayModel` with `match.model: opencode-go/<alias>`.

OpenCode Go expects a session ID from coding-agent clients (Claude Code,
Codex, Hermes, Pi). Simple API clients such as memini and Securo's
assistant may need a session header; verify chat calls after rollout.
This change only adds the new stack and moves consumers over;
`ai/litellm` and `ai/litellm-operator` are removed in the follow-up PR.
