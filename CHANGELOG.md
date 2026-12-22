# Changelog

## 0.1.0 - 2026-12-22

First release: a subset port of the server half of the MCP Ruby SDK v1.14.0
for Spinel.

- `MCP::Server` with `handle_json`: `initialize`, `ping`, `logging/setLevel`,
  tools, prompts and resources.
- `MCP::Tool`, `MCP::Tool::Response`, `MCP::Tool::Annotations`, `MCP::Prompt`,
  `MCP::Resource` and `MCP::Content::Text`.
- `MCP::Server::Transports::StdioTransport`, on an `MCP::ServerSession`
  (a second `initialize` on one connection is refused; a blank line is
  answered Parse error, as ruby-sdk).
- `MCP::Args` for typed access to arguments (String or Symbol keys).
- Errors as ruby-sdk: Integer ids past 128 bits refused, a non-object
  `_meta` refused, array params refused on the list methods, a non-String
  tool name not found, `data: ""` sent, a `RequestError` raised in a tool
  answered as raised, and results nested too deep answered `-32603` with
  the id (`handle_json` never raises).
- `Tool::Response` as ruby-sdk: nil content is `[]`, `isError` is a
  boolean, non-object structured content is mirrored into `content` when no
  content is given. `Prompt::Result` takes Hash messages; read handlers may
  return Hashes; `ResourceNotFoundError.new(uri, request)`.
- Definitions as ruby-sdk: class-DSL schemas take a Hash or any keywords,
  invalid schemas (`type`, `required`, `properties`, `items`) and unknown
  annotation keys raise `ArgumentError`, an `Annotations` is accepted,
  nameless prompts and resources without uri or name are refused,
  `Tool::Defined` / `Prompt::Defined` have the class form's readers and
  copy on `to_h`, and `return` in a define block written in a finished
  method gives its value.
