# Configuring the SWIRL MCP Server (optional)

SWIRL 5 includes a built-in MCP (Model Context Protocol) server that exposes federated search, result paging, source discovery, document reading, and RAG answers with citations as tools for Claude, Microsoft Copilot, and any other MCP host.

In this bundle the MCP server runs as its own container (`swirl_mcp`) from the same SWIRL image, using the streamable HTTP transport on port 8675.

## Setup

1. Set `SWIRL_MCP_TOKEN` in `.env` to a random value of **at most 40 characters** (for example `openssl rand -hex 20`); it becomes the API token key, which is limited to 40 characters (this is in the REQUIRED section). The setup job provisions a matching API token for the user named by `SWIRL_MCP_USER` (default `admin`), and the MCP container authenticates to SWIRL with it.
2. Start the stack with the `all` profile, or add `--profile mcp` to your usual profiles.
3. The MCP endpoint is available on the SWIRL host at `http://localhost:8675/mcp`. Change the host port with `SWIRL_MCP_PORT` in `.env`.
4. To accept MCP clients from other machines, set `SWIRL_MCP_PUBLISH_ADDRESS="0.0.0.0"` in `.env` and restart; the endpoint is then `http://<your-host>:8675/mcp`. Read the security notes below first.

## Connecting a client

Example Claude configuration (streamable HTTP):

```json
{
  "mcpServers": {
    "swirl": {
      "type": "http",
      "url": "http://localhost:8675/mcp"
    }
  }
}
```

## Security notes

- Treat `SWIRL_MCP_TOKEN` as a secret: all MCP requests act as the SWIRL user the token belongs to, with that user's source permissions.
- The MCP port has no client authentication of its own: whoever can reach it acts as that SWIRL user. This is why it is published on the SWIRL host only by default. If you set `SWIRL_MCP_PUBLISH_ADDRESS="0.0.0.0"`, keep the port on a trusted network or behind a proxy that authenticates callers, and never expose it to the public internet.
- Prefer a dedicated, non-admin account for MCP. Set `SWIRL_API_USERNAME` and `SWIRL_API_PASSWORD` to have one created at first setup, and set `SWIRL_MCP_USER` to the same name. Sources that need a personal sign-in (Microsoft 365, Google) return results only after someone signs in to SWIRL as that account and connects them.
- `SWIRL_MCP_USER` is applied when the stack is first set up. To change the account on an existing installation, run `python manage.py ensure_token <username>` in the `swirl_app` container after removing the token from the previous account.
- Where several people use MCP, run the MCP server in OIDC mode so each caller is authenticated and acts as themselves; see the MCP Server Guide.

Full tool reference: [MCP Server Guide](https://docs.swirlaiconnect.com/MCP-Guide-Enterprise).
