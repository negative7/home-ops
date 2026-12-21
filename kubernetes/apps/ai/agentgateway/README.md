# agentgateway + CLIProxyAPI

`agentgateway` (Gateway API native, controller + CRDs) replaces the
LiteLLM proxy and MCP gateway. It exposes two listeners on the ClusterIP
Service `agentgateway.ai:8080` (LLM, OpenAI-compatible) and `:8081` (MCP,
streamable HTTP). `llm.negative7.com` is an HTTPS HTTPRoute on
`envoy-internal` in front of the LLM listener for clients that require HTTPS.
The read-only built-in UI is exposed at `https://agentgateway.negative7.com/ui/`
on `envoy-internal`, gated by Kanidm OIDC (`admins` group); the `agentgateway-ui`
Service forwards to the proxy admin port `15000` (enabled on `0.0.0.0` via
`AgentgatewayParameters.spec.rawConfig` and allowed only from `envoy-internal`).

`cliproxyapi` fronts the OpenCode Go subscription at
`https://opencode.ai/inference/go/openai/v1`. Its config maps client
aliases such as `opencode-go/kimi-k3` to upstream model IDs. Other models
(Neuralwatt, OpenRouter, the workstation llama-swap models) are defined as
`AgentgatewayModel` resources in `config/models/upstream.yaml`.
ChatGPT/OpenAI models were deliberately dropped; the remaining OpenRouter
chat model is retained.

## 1Password items

All items live in the `home-cluster` vault and use the ClusterSecretStore
`onepassword-connect`. Gateway keys are consolidated into two LOGIN items
with concealed custom fields:

- `agentgateway`
  - `cliproxyapi` — key agentgateway sends to cliproxyapi; also the value
    cliproxyapi accepts in `access.api-keys`.
  - `memini` — memini gateway key (also mounted as `key`).
  - `securo` — Securo gateway key (also mounted as `key`).
  - `karakeep` — Karakeep AI tagging/summarization key (also mounted as
    `key` in `selfhosted`).
  - `open-webui` — Open WebUI LLM chat and MCP Bearer key (same key for both).
  - `workstation` — Claude Code / Codex; copy the value into the local
    client config.
  - `claude_desktop` — copy the value into the local client config.
- `cliproxyapi`
  - `management_key` — CLIProxyAPI management UI key (`secret-key`).

Provider secrets stay in their own items: `opencode` (`api_key` for OpenCode
Go), `litellm` (`NEURALWATT_API_KEY`, `OPENROUTER_API_KEY`), `context7`,
`actual`, `home-assistant`, `securo` and `unifi_controller`.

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
Karakeep's automatic tagging and summarization use `opencode-go/gpt-6-luna`
for both text and image inference; it supports structured output and does
not need a session header. Its semantic-search embeddings go directly to
OpenRouter (`openai/text-embedding-3-small`, 1536 dims) because CLIProxyAPI
has no `/v1/embeddings` and agentgateway defines no embedding model; the
key is the `litellm` item's `OPENROUTER_API_KEY`.
LiteLLM and its operator have been removed; the `llm.negative7.com`
hostname points at agentgateway.
