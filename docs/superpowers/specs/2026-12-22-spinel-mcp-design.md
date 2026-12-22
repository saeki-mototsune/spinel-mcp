# spinel-mcp: the MCP Ruby SDK for Spinel — design

Date: 2026-12-22 · Status: approved (approach and scope), details below are
the builder's calls unless marked otherwise.

## Intent

A Spinel package that lets a Spinel program expose an MCP (Model Context
Protocol) server in a few dozen lines, shaped like the official Ruby SDK
(<https://github.com/modelcontextprotocol/ruby-sdk>, gem `mcp`). It is
registered in spin-index so the ecosystem can `spin add mcp`, and Daicho
(saeki-mototsune/Daicho) is meant to replace its own ~1,200-line MCP code
(`app/lib/daicho/mcp.rb`, `mcp_tools.rb`, the stdio loop in `cli.rb`) with it
later.

## Goals (v0.1)

- Package name `mcp`, repo `saeki-mototsune/spinel-mcp`, `require "mcp"`,
  module `MCP`. Same name as the gem = a subset-compatible port (spin-index
  convention), so the public shapes follow ruby-sdk.
- `MCP::Server`
  - `MCP::Server.new(name:, version: "0.1.0", title: nil, description: nil,
    website_url: nil, instructions: nil, tools: [], prompts: [],
    resources: [], server_context: nil, capabilities: nil)`.
  - `handle_json(text) -> String`: one JSON-RPC message in, the answer's
    JSON text out, `""` when nothing is to be answered (notification, a
    client's response). This is the single integration point for any HTTP
    layer (spinel-http, CyberTrain) — the same contract as Daicho's
    `Mcp.reply_to`.
  - Methods answered: `initialize`, `ping`, `tools/list`, `tools/call`,
    `prompts/list`, `prompts/get`, `resources/list`, `resources/read`,
    `resources/templates/list` (empty list), `notifications/initialized`
    (and any notification: ignored). Others: `-32601 Method not found`.
  - `logging/setLevel` answers `{}` (the level is stored, nothing is sent).
  - Capabilities: ruby-sdk's defaults,
    `{"tools":{"listChanged":true},"prompts":{"listChanged":true},"resources":{"listChanged":true},"logging":{}}`,
    unless `Server.new(capabilities:)` gives a Hash (Daicho, on stateless
    HTTP, passes one without `listChanged`).
  - Protocol versions (ruby-sdk `Configuration`): the handshake versions are
    `2025-11-25`, `2025-06-18`, `2025-03-26`, `2024-11-05`; the client's
    version is echoed when it is one of them, otherwise `2025-11-25` is
    offered. `serverInfo` holds name, title, version, description,
    websiteUrl (nil ones left out); `description` is dropped for
    versions <= 2025-06-18, `title` and `websiteUrl` for <= 2025-03-26, and
    `instructions` for 2024-11-05.
  - `define_tool(name:, description:, input_schema:, ...) { |args, ctx| ... }`,
    `define_prompt`, `define_resource` block forms.
  - Errors follow ruby-sdk's `JsonRpcHandler` exactly: the error object is
    `{"code", "message", "data"}` with the generic message and the detail in
    `data`; a response to a message whose id cannot be read has no `id`.
    - not JSON: `-32700 "Parse error"`, no id
    - not an object / no `jsonrpc: "2.0"` / bad method: `-32600 "Invalid Request"`
    - a JSON array (batch): `-32600 "Invalid Request"`, data
      `"Batches are not supported"` (deliberate difference: ruby-sdk still
      takes batches; protocol 2025-06-18 removed them)
    - unknown method: `-32601 "Method not found"`, data = the method name
    - unknown tool: `-32602 "Invalid params"`, data `"Tool not found: NAME"`;
      prompt `"Prompt not found: NAME"`; resource `"Resource not found: URI"`
    - `arguments` present and not an object: `-32602`, data
      `"Invalid arguments: expected an object"`
    - a required argument missing (from `input_schema` `required`): a
      *result* with `isError: true` and text
      `"Missing required arguments: a, b"`
    - an exception raised inside a tool: `-32603 "Internal error"`, data
      `"Internal error calling tool NAME"` (the exception message is not
      sent: CWE-209, as ruby-sdk); `MCP::Server.new(exception_reporter:)`
      is not offered in v0.1 — the message goes to `$stderr` instead.
    - any other exception while answering: `-32603 "Internal error"`, no data.
- `MCP::Tool` — subclass with class-level DSL: `tool_name`, `title`,
  `description`, `input_schema(properties:, required:)`, `output_schema`,
  `annotations(...)`, `meta`; `self.call(args, server_context)`;
  `MCP::Tool.define(...) { |args, ctx| }`. Default name is the snake_case of
  the class name (ruby-sdk's `handle_from_class_name`). Name validation as
  ruby-sdk (1–128 chars, `[A-Za-z0-9_.-]`).
- `MCP::Tool::Response.new(content, error: false, structured_content: nil)`
  with `to_h`.
- `MCP::Tool::Annotations` (read_only_hint, destructive_hint,
  idempotent_hint, open_world_hint, title).
- `MCP::Prompt` (class DSL + `define`, `MCP::Prompt::Argument`,
  `MCP::Prompt::Message`, `MCP::Prompt::Result`), `MCP::Content::Text`.
- `MCP::Resource.new(uri:, name:, description:, mime_type:)` plus a read
  handler (`server.resources_read_handler { |params| ... }`, as ruby-sdk),
  `MCP::Resource::TextContents`.
- `MCP::Server::Transports::StdioTransport.new(server).open`: one message
  per line on stdin, answers on stdout, stops at EOF.
- `MCP::ServerContext`-equivalent: the `server_context` given to
  `Server.new(server_context:)` is passed to every tool / prompt call
  unchanged (Daicho passes its org id this way).
- Typed argument access for Spinel: `MCP::Args` wraps the parsed
  `arguments` object and gives `str(key)`, `int(key)`, `float(key)`,
  `bool(key)`, `obj(key)`, `array(key)`, `key?(key)`, `to_h`. Each returns
  one type on every path (Daicho's `J` rules), so tool bodies never meet a
  poly value.
- `MCP::JSON` helpers internal to the package carry Daicho's narrowing
  (`J.obj/str/int/...`).
- Tests are `spin test` snapshot programs under `test/` (CRuby is the
  oracle) plus an example `examples/stdio` app built in CI.
- Published to spin-index (`packages/mcp.toml`) by PR via `spin publish`.

## Non-goals (v0.1)

Client (`MCP::Client`), OAuth (both sides), Streamable HTTP transport
with sessions / SSE, tasks, skills, apps, elicitation, sampling, roots,
completions, logging/setLevel, progress, cancellation, subscriptions,
pagination cursors, JSON Schema validation of tool arguments (the schema is
advertised, not enforced), instrumentation callbacks, configuration
objects (`MCP.configure`). Each is a later version if someone needs it.

## Anti-goals

- An API that only looks like ruby-sdk but answers differently on the wire:
  the JSON produced for a given server must match what ruby-sdk produces
  for the same definitions (key names, `isError`, capabilities shape).
- Code that compiles under Spinel only through poly values leaking into
  user code: user tool bodies must get typed values.
- Depending on CyberTrain or spinel-http: the package has no dependencies.

## Constraints

- Spinel AOT: no `eval`, no runtime-computed `define_method`, kwargs splat
  of runtime-keyed hashes is not something to rely on, JSON-parsed values
  are poly and must be narrowed with `case ... when` before typed calls
  (Daicho `json.rb`, CyberTrain NOTES rules 8/9/11/14/34: one return type
  per method, `Time` before `Hash/Array` in `case`, distinct method names
  program-wide when signatures differ).
- Must also run under CRuby (spin test uses CRuby as oracle).
- Only stdlib `json`.

## Deliberate differences from ruby-sdk (documented in README)

1. `Tool.call(args, server_context)` — positional, `args` is `MCP::Args`,
   instead of `call(message:, server_context:)` keywords. Reason: the keys
   come from JSON at run time; spreading them into keywords needs runtime
   keyword binding Spinel's whole-program typing cannot give typed. Same for
   `Prompt.template(args, server_context)` and the `define_*` blocks.
2. Content items are Hashes with String keys (`{"type" => "text", "text" => ...}`),
   or `MCP::Content::Text`; Symbol-keyed hashes are accepted and converted.
3. No HTTP transport class: `handle_json` is the HTTP integration point.

## Approaches considered

1. **Subset port of ruby-sdk with Spinel-typed arguments (chosen).** Same
   names and wire output as the gem; only `call`'s signature differs.
   Familiar to Ruby users, Daicho-compatible, publishable as `mcp`.
2. **Spinel-native API (Daicho style: names + case dispatch).** Least
   compiler risk, but not recognisable as the SDK and would have to be named
   `spinel-mcp`, which the user did not want.
3. **Full port including client and HTTP transports.** 23k lines upstream;
   too large for a first release and not needed by Daicho.

## Risks to check first (spike)

- Class-level DSL (class ivars set in a subclass body) and calling
  `tool_class.call(args, ctx)` on a Class held in an Array of mixed tool
  classes compile under Spinel.
- `define_tool { |args, ctx| }` storing a Proc and calling it.
- Hashes with poly values built and `JSON.generate`d.

If the class-held-in-array dispatch does not compile, fall back to tool
*instances* (`MCP::Tool` objects holding a Proc) internally while keeping
the class DSL as the user surface if possible; record any API change in the
README differences section.

## Spike results (2026-12-22, spinel 2026.12.21.20494 cb807c61)

- Class-level DSL with class ivars in subclass bodies, and calling class
  methods on tool classes held in an Array (`tools.each { |t| t.call(a, ctx) }`)
  compile and run.
- **A class method named like a builtin (`to_h`) called on a Class held in
  a variable raises NoMethodError at run time** (it dispatches to the
  builtin). Rule: everything the server calls on a tool / prompt class goes
  through `mcp_`-prefixed names (`mcp_definition`, `mcp_name`, ...); the
  public `to_h` exists and just calls `mcp_definition`, for user code that
  calls it on a constant.
- `Class.new(self)` is refused; `Class.new(Tool)` (constant superclass) works,
  so `Tool.define` / `Prompt.define` build `Class.new(MCP::Tool)` and store
  the block in a class ivar that the base `call` invokes.
- Procs from blocks, keyword-argument constructors with defaults, poly
  Hashes through `JSON.generate`, `$stdin.gets` loops and
  `rescue JSON::ParserError` all work.

## Left to the builder

File layout (`mcp.rb`, `mcp/*.rb`), internal helper names, how many test
programs, exact README wording, CHANGELOG.
