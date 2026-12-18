# agentgateway + CLIProxyAPI

`agentgateway` (Gateway API native, controller + CRDs) replaces the
LiteLLM proxy and MCP gateway. It exposes two listeners on the ClusterIP
Service `agentgateway.ai:8080` (LLM, OpenAI-compatible) and `:8081` (MCP,
streamable HTTP). `llm.negative7.com` is an HTTPS HTTPRoute on
`envoy-internal` in front of the LLM listener for clients that require HTTPS.

`cliproxyapi` fronts the OpenCode Go subscription at
`https://opencode.ai/inference/go/openai/v1`. Its config maps client
aliases such as `opencode-go/kimi-k3` to upstream model IDs. Other models
(Neuralwatt, OpenRouter, the workstation llama-swap models) are defined as
`AgentgatewayModel` resources in `config/models/upstream.yaml`.
ChatGPT/OpenAI models were deliberately dropped; the OpenRouter embedding and
rerank models for memini are retained.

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
`home-assistant`, `securo`, `unifi_controller`. The `litellm` item is kept
for the Neuralwatt and OpenRouter keys.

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
LiteLLM and its operator have been removed; the `llm.negative7.com`
hostname points at agentgateway.
