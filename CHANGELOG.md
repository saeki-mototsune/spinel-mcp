# Changelog

## Unreleased

Builds and passes its tests on Spinel 2026.12.22 (as well as 2026.11.29).

- `MCP::Client` looks up the transport methods it may skip with
  `method_defined?` on the transport's class instead of `respond_to?`, which
  Spinel 2026.12.22 cannot compile once a program's clients hold transports
  of more than one class (for example one over Stdio and one over HTTP).
- Tests: the HTTP test server compares bytes (2026.12.22's `start_with?` is
  false before a stray UTF-8 continuation byte), and the stdio test server
  tags the environment it reads as UTF-8, which json 3 needs.

## 0.2.0 - 2026-12-22

Adds the client: a subset port of ruby-sdk 1.14.0's `MCP::Client` on the
`initialize` lifecycle. The differences are in the README.

- `MCP::Client`: `connect`, `ping`, tools, prompts, resources and resource
  templates (with pagination), `call_tool`, `read_resource`, `get_prompt`,
  and ruby-sdk's error classes.
- `MCP::Client::Stdio`, loaded by `require "mcp"`, which now also requires
  `securerandom`.
- `MCP::Client::HTTP` (Streamable HTTP with sessions and SSE answers), loaded
  by `require "mcp/client/http"`; https under Spinel needs
  `require "openssl"`.
- `examples/client`.

Known issue: matz/spinel main f7d08816 (unreleased) fails to compile a program
that builds an `MCP::Client` over Stdio and another over HTTP (an internal
compiler error); release 2026.11.29 compiles it, and either transport alone
compiles on both.

## 0.1.1 - 2026-12-22

Closes most of the remaining differences from ruby-sdk 1.14.0 (those left are
in the README).

- `tools/call` validates arguments against the input schema and answers
  `Invalid arguments: ...` (`isError: true`), as ruby-sdk;
  `MCP::Server.new(validate_tool_call_arguments: false)` turns it off. A
  validator failure is answered `-32603`, as are, when reached, a `$ref` that
  resolves to no schema and a `patternProperties` name that does not compile.
  Calls whose arguments do not match the schema, which 0.1.0 ran, are now
  refused: a tool whose schema says `integer` while clients send `"25"`
  (which 0.1.0's `args.int` read as 25) now answers ``Invalid arguments: value
  at `/n` is not an integer``. Fix the schema, or pass
  `validate_tool_call_arguments: false` to keep 0.1.0's behavior.
- `MCP::Tool::Schema`: a validator for a practical subset of JSON Schema
  2020-12, with json_schemer's messages, used for arguments and for the
  definition-time checks.
- Definitions: every supported keyword is checked, and patterns that do not
  compile (under Spinel, also a Unicode property its engine lacks, such as
  `\p{Hiragana}` in 2026.11.29), non-local `$ref`s, and schemas too deep or
  too large raise `ArgumentError`.
- JSON-RPC batches are answered, as ruby-sdk. A client's response object is
  now answered `-32600` (0.1.0 answered nothing).
- `StdioTransport.new(max_line_bytes:)` (default 4 MiB): a longer line ends
  the connection. Ctrl-C ends `open` without a backtrace.
- A `define_resource` block may also return a `TextContents`, a Hash or an
  Array of them.
- Annotation values are sent as given, not coerced to booleans.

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
