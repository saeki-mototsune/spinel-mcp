# Changelog

## 0.1.0 - 2026-12-22

First release: a subset port of the server half of the MCP Ruby SDK v1.14.0
for Spinel.

- `MCP::Server` with `handle_json`: `initialize`, `ping`, `logging/setLevel`,
  tools, prompts and resources.
- `MCP::Tool`, `MCP::Tool::Response`, `MCP::Tool::Annotations`, `MCP::Prompt`,
  `MCP::Resource` and `MCP::Content::Text`.
- `MCP::Server::Transports::StdioTransport`.
- `MCP::Args` for typed access to arguments.
