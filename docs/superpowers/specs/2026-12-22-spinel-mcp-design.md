# spinel-mcp: the MCP Ruby SDK for Spinel — design

Date: 2026-12-22 · Status: approved (approach and scope), details below are
the builder's calls unless marked otherwise.

> **Built.** This spec was updated after implementation to describe what v0.1
> does; where it once said otherwise, the code and ruby-sdk v1.14.0 won.

## Intent

A Spinel package that lets a Spinel program expose an MCP (Model Context
Protocol) server in a few dozen lines, shaped like the official Ruby SDK
(<https://github.com/modelcontextprotocol/ruby-sdk>, gem `mcp`). It is
registered in spin-index so the ecosystem can `spin add mcp`, and existing
Spinel apps with their own hand-written MCP code are meant to move over to it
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
    layer (such as spinel-http) — the same contract an existing app's
    hand-written MCP handler uses.
  - (Superseded in 0.1.1: a client's response is answered `-32600`, as
    ruby-sdk, not `""`.)
  - Methods answered: `initialize`, `ping`, `tools/list`, `tools/call`,
    `prompts/list`, `prompts/get`, `resources/list`, `resources/read`,
    `resources/templates/list` (empty list), `logging/setLevel`,
    `notifications/initialized` (and any notification: ignored, answered
    `""`). Others: `-32601 Method not found`. A `notifications/*` method sent
    with an id is a request no handler serves: `-32601`, data the method
    name, as ruby-sdk.
  - `logging/setLevel` answers `{}` (the level is stored, nothing is sent);
    an unknown level is `-32602`, data `"Invalid log level LEVEL"`.
  - A method of a capability the server does not declare (for example
    `prompts/list` with `capabilities: {"tools" => {}}`) is `-32601`, data
    `"Server does not support prompts (required for prompts/list)"`.
  - Capabilities: ruby-sdk's defaults,
    `{"tools":{"listChanged":true},"prompts":{"listChanged":true},"resources":{"listChanged":true},"logging":{}}`,
    unless `Server.new(capabilities:)` gives a Hash (a server on stateless
    HTTP passes one without `listChanged`).
  - Protocol versions (ruby-sdk `Configuration`): the handshake versions are
    `2025-11-25`, `2025-06-18`, `2025-03-26`, `2024-11-05`; the client's
    version is echoed when it is one of them, otherwise `2025-11-25` is
    offered. `serverInfo` holds name, title, version, description,
    websiteUrl (nil ones left out); `description` is dropped for
    versions <= 2025-06-18, `title` and `websiteUrl` for <= 2025-03-26, and
    `instructions` for 2024-11-05.
  - `define_tool(name:, description:, input_schema:, ...) { |args, ctx| ... }`,
    `define_prompt`, `define_resource` block forms. A tool or prompt without
    a name (an anonymous prompt class included) is refused at registration
    with ruby-sdk's `ArgumentError` ("A tool must have a name to be
    registered. ..."); a resource with a nil `uri` or `name` likewise
    ("A resource must have uri and name (URI): name is missing.").
  - `handle_json(text, session = nil)` holds no per-request state on the
    server, so threads may share one server; `server_context` is fixed at
    `Server.new` (no writer): a caller-dependent context means a server per
    caller. The per-connection state ruby-sdk keeps (a second `initialize`
    is refused) lives in `MCP::ServerSession.new(server:)`, whose
    `handle_json(text)` passes itself; the stdio transport makes one per
    `open`. `handle_json` never raises.
  - Errors follow ruby-sdk's `JsonRpcHandler` exactly: the error object is
    `{"code", "message", "data"}` with the generic message and the detail in
    `data`; a response to a message whose id cannot be read has no `id`.
    - not JSON (a blank stdio line included): `-32700 "Parse error"`, no id
    - not an object / no `jsonrpc: "2.0"` / bad method: `-32600 "Invalid Request"`
    - an Integer id wider than 128 bits: `-32600`, data `"Request ID must be
      an integer of at most 128 bits"`, no id
    - a second `initialize` on one ServerSession: `-32600`, data
      `"Invalid Request: Server already initialized"`
    - `params._meta` present and not an object or null, on any served
      method: `-32602`, message and data `"Invalid params: _meta must be an
      object"`
    - array params on `tools/list`, `prompts/list`, `resources/list`,
      `resources/templates/list`: `-32602 "Invalid params"`
    - a JSON array (batch): `-32600 "Invalid Request"`, data
      `"Batches are not supported"` (deliberate difference: ruby-sdk still
      takes batches; protocol 2025-06-18 removed them)
    - unknown method: `-32601 "Method not found"`, data = the method name
      (`""` included: only a missing data is left out)
    - unknown tool (or a `name` that is not a String): `-32602 "Invalid
      params"`, data `"Tool not found: NAME"`
    - unknown prompt: `-32602`, message and data both `"Prompt not found NAME"`
      (no colon, as ruby-sdk); a missing prompt argument likewise
      `"Missing required arguments: a, b"`
    - unknown resource (`MCP::Server::ResourceNotFoundError`): `-32602`,
      message `"Resource not found: URI"`, data the object `{"uri": URI}`
    - `arguments` present and not an object: `-32602`, data
      `"Invalid arguments: expected an object"`
    - a required argument missing (from `input_schema` `required`): a
      *result* with `isError: true` and text
      `"Missing required arguments: a, b"`
    - an exception raised inside a tool: `-32603 "Internal error"`, data
      `"Internal error calling tool NAME"` (the exception message is not
      sent: CWE-209, as ruby-sdk); `MCP::Server.new(exception_reporter:)`
      is not offered in v0.1 — the message goes to `$stderr` instead. A
      `RequestError` a tool raises (`ResourceNotFoundError`) is answered as
      raised.
    - a result nested deeper than JSON writes (100 levels), or holding
      itself: `-32603 "Internal error"` with the id and no data.
    - an exception raised inside any other method handler (a prompt
      template, a resource block or `resources_read_handler`, or a read
      handler result that is not an Array): `-32603 "Internal error"`, data
      `"Internal error handling METHOD request"`, logged to `$stderr`.
    - only the last-resort guard around `handle_json` answers `-32603
      "Internal error"` with no data (and no id).
- `MCP::Tool` — subclass with class-level DSL: `tool_name`, `title`,
  `description`, `input_schema` / `output_schema` (keywords or one Hash, any
  JSON Schema keywords), `annotations(...)` (the five keywords, or an
  `MCP::Tool::Annotations`; another key is an `ArgumentError`), `meta`;
  `self.call(args, server_context)`;
  `MCP::Tool.define(...) { |args, ctx| }`, which returns an
  `MCP::Tool::Defined` instance (not a `Class.new`) with the class form's
  readers and a `to_h` that is a copy. Its `input_schema:`,
  `output_schema:` and `annotations:` Hashes take Symbol or String keys; a
  schema is emitted as ruby-sdk's `Schema#to_h`: `"$schema"` first (unless
  given), the given keys in their order, then `"type": "object"` when absent
  (for an output schema, when no root keyword such as `type`, `$ref` or
  `oneOf` is given). Default name is the snake_case of
  the class name (ruby-sdk's `handle_from_class_name`). Name validation as
  ruby-sdk (1–128 chars, `[A-Za-z0-9_.-]`). A schema whose `type`,
  `required`, `properties` or `items` the metaschema refuses raises
  ruby-sdk's `ArgumentError` ("Invalid JSON Schema: ...").
- `MCP::Tool::Response.new(content = nil, error: false,
  structured_content: nil)` with `to_h`; nil content is `[]`, `isError` a
  boolean, and with no content given a non-object `structuredContent` is
  also sent as its JSON text in `content` (ruby-sdk's fallback).
- `MCP::Tool::Annotations` (read_only_hint, destructive_hint,
  idempotent_hint, open_world_hint, title).
- `MCP::Prompt` (class DSL + `define`, which returns an
  `MCP::Prompt::Defined` instance; `MCP::Prompt::Argument`,
  `MCP::Prompt::Message`, `MCP::Prompt::Result`, whose messages may be
  Hashes), `MCP::Content::Text`.
  `Prompt.arguments` is `[]` when none are declared.
- `MCP::Resource.new(uri:, name:, title:, description:, mime_type:)` plus a
  read handler, `server.resources_read_handler { |params, server_context| }`
  where `params` is an `MCP::Args`, returning an Array of
  `MCP::Resource::TextContents` or wire-form Hashes;
  `ResourceNotFoundError.new(uri, request = nil)`; `define_resource(uri:, name:, ...)
  { |uri, server_context| String }`. `resources/read` tries the
  `define_resource` block for the URI first, then the handler.
- `MCP::Server::Transports::StdioTransport.new(server, input: $stdin,
  output: $stdout).open`: one message per line in (a blank one is answered
  Parse error, as ruby-sdk), answers out, stops at EOF or `close`, on one
  `MCP::ServerSession`. UTF-8 is set on `STDIN`/`STDOUT` only when they are
  the streams served.
- `MCP::ServerContext`-equivalent: the `server_context` given to
  `Server.new(server_context:)` is passed to every tool / prompt call
  unchanged (an app can pass an org id this way).
- Typed argument access for Spinel: `MCP::Args` wraps the parsed
  `arguments` object and gives `str(key)`, `int(key)`, `float(key)`,
  `bool(key)`, `obj(key)`, `array(key)`, `key?(key)`, `to_h` (String or
  Symbol keys). Each returns one type on every path (the `J` narrowing
  rules), so tool bodies never meet a poly value; Strings are never frozen
  literals. `int` keeps numbers of at most 18 digits (0 past that).
- `MCP::J` helpers carry the narrowing (`J.obj/str/int/...`); user
  code uses them to narrow `server_context`.
- Tests are `spin test` snapshot programs under `test/` (CRuby is the
  oracle) plus an example `examples/stdio` app built in CI.
- Published to spin-index (`packages/mcp.toml`) by PR via `spin publish`.

## Non-goals (v0.1)

Client (`MCP::Client`), OAuth (both sides), Streamable HTTP transport
with sessions / SSE, tasks, skills, apps, elicitation, sampling, roots,
completions, log notifications (`logging/setLevel` only stores the level),
progress, cancellation, subscriptions,
pagination cursors, JSON Schema validation of tool arguments (the schema is
advertised, not enforced), instrumentation callbacks, configuration
objects (`MCP.configure`). Each is a later version if someone needs it.

## Anti-goals

- An API that only looks like ruby-sdk but answers differently on the wire:
  the JSON produced for a given server must match what ruby-sdk produces
  for the same definitions (key names, `isError`, capabilities shape).
- Code that compiles under Spinel only through poly values leaking into
  user code: user tool bodies must get typed values.
- Depending on an HTTP framework such as spinel-http: the package has no dependencies.

## Constraints

- Spinel AOT: no `eval`, no runtime-computed `define_method`, kwargs splat
  of runtime-keyed hashes is not something to rely on, JSON-parsed values
  are poly and must be narrowed with `case ... when` before typed calls
  (Spinel typing rules: one return type
  per method, `Time` before `Hash/Array` in `case`, distinct method names
  program-wide when signatures differ).
- Must also run under CRuby (spin test uses CRuby as oracle).
- Only stdlib `json`.

## Deliberate differences from ruby-sdk (as the README lists them)

1. A tool is `call(args, server_context)`, both positional, not
   `call(message:, server_context:)` keywords; `args` is an `MCP::Args`.
   Same for `Prompt.template(args, server_context)` and the `define_tool` /
   `define_prompt` blocks. The keys come from JSON at run time, so they
   cannot become typed keywords under Spinel.
2. A `define_resource` block takes `(uri, server_context)` and returns a
   String.
3. A `resources_read_handler` block takes `(params, server_context)`, where
   `params` is an `MCP::Args` (`params.str("uri")`, not `params[:uri]`).
4. `resources/read` tries a `define_resource` block for the URI first, then
   the `resources_read_handler`.
5. `Tool.define` and `Prompt.define` return instances (`MCP::Tool::Defined`,
   `MCP::Prompt::Defined`), not classes.
6. Content items are Hashes with String keys (`{"type" => "text", ...}`) or
   `MCP::Content::Text`; Symbol-keyed Hashes are accepted and converted.
7. No HTTP transport class: `handle_json` is the integration point.
8. JSON-RPC batches are refused with `-32600 Invalid Request`.
9. Arguments are not validated against the JSON Schema; only missing
   required arguments are reported.
10. The stdio transport has no cap on the size of a line and no quiet Ctrl-C
    handling.
11. The stdio transport sets UTF-8 on `STDIN` and `STDOUT` when it serves
    them; a stream passed as `input:` or `output:` keeps its encoding.
12. ruby-sdk turns `define_*` blocks into methods (`return` gives the value,
    `self` is the class). Under Spinel a block cannot become a method: `self`
    stays the writer's, and `return` gives the value only when it reaches
    the call as a LocalJumpError (the writing method has returned); at a
    script's top level CRuby ends the script, and in a still-running method
    both runtimes return from it. `next value` is the portable way out.
13. Tool schemas are checked against the metaschema for `type`, `required`,
    `properties` and `items` only; annotation hints are read as booleans.
14. `Server#handle_json` without a `ServerSession` keeps no connection
    state, so it answers a second `initialize`.

## Approaches considered

1. **Subset port of ruby-sdk with Spinel-typed arguments (chosen).** Same
   names and wire output as the gem; only `call`'s signature differs.
   Familiar to Ruby users, compatible with existing apps, publishable as `mcp`.
2. **Spinel-native API (names + case dispatch).** Least
   compiler risk, but not recognisable as the SDK and would have to be named
   `spinel-mcp`, which the user did not want.
3. **Full port including client and HTTP transports.** 23k lines upstream;
   too large for a first release and not needed by current users.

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
  but one `Class.new` call site is a single class under Spinel, so every
  `define` would overwrite the last. Built instead: `Tool.define` /
  `Prompt.define` return `MCP::Tool::Defined` / `MCP::Prompt::Defined`
  instances holding the definition and the block.
- matz/spinel 2026.11.29 does not compile `set_encoding` on an ivar that
  holds a File in one program path and a StringIO in another, nor on
  `$stdout` once the program has put a StringIO there; the stdio transport
  therefore calls it on the `STDIN` / `STDOUT` constants.
- Procs from blocks, keyword-argument constructors with defaults, poly
  Hashes through `JSON.generate`, `$stdin.gets` loops and
  `rescue JSON::ParserError` all work.

## Left to the builder

File layout (`mcp.rb`, `mcp/*.rb`), internal helper names, how many test
programs, exact README wording, CHANGELOG.
