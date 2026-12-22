# spinel-mcp

A [Model Context Protocol](https://modelcontextprotocol.io) server and client
library for [Spinel](https://github.com/matz/spinel): package `mcp`, module
`MCP`.

It is a subset port of the official
[MCP Ruby SDK](https://github.com/modelcontextprotocol/ruby-sdk) (gem `mcp`)
v1.14.0: a server (tools, prompts, resources, a JSON-RPC entry point and the
stdio transport) and a [client](#client) (stdio and Streamable HTTP). Names
and the JSON on the wire follow ruby-sdk; the differences are listed for the
[server](#differences-from-ruby-sdk) and the
[client](#client-differences-from-ruby-sdk). It also runs under CRuby, and
needs only the standard library (`json` and `securerandom`; `net/http` and
`uri` for the HTTP client).

## Install

Once the package is published to spin-index:

```toml
[dependencies]
mcp = "~> 0.2"
```

Or straight from git:

```toml
[dependencies]
mcp = { git = "https://github.com/saeki-mototsune/spinel-mcp", ref = "v0.2.0" }
```

## Quick Start

A server with one tool, served over stdio. This is `bin/stdio.rb` (also built
and checked in CI as `examples/stdio`):

```ruby
require "mcp"

# Create a simple tool
class ExampleTool < MCP::Tool
  description "A simple example tool that echoes back its arguments"
  input_schema(
    properties: {
      message: { type: "string" },
    },
    required: ["message"]
  )

  class << self
    def call(args, server_context)
      MCP::Tool::Response.new([{
        type: "text",
        text: "Hello from example tool! Message: #{args.str("message")}",
      }])
    end
  end
end

# Set up the server
server = MCP::Server.new(
  name: "example_server",
  tools: [ExampleTool],
)

# Create and start the transport
transport = MCP::Server::Transports::StdioTransport.new(server)
transport.open
```

Build it, run it, and send JSON-RPC requests on stdin, one per line:

```console
$ spin build && build/bin/stdio
{"jsonrpc":"2.0","id":"1","method":"ping"}
{"jsonrpc":"2.0","id":"2","method":"tools/list"}
{"jsonrpc":"2.0","id":"3","method":"tools/call","params":{"name":"example_tool","arguments":{"message":"Hello"}}}
```

## Stdio transport

`MCP::Server::Transports::StdioTransport.new(server, input: $stdin, output: $stdout, max_line_bytes: 4 * 1024 * 1024)`
reads one message (or batch) per line and writes one answer per line. A line
that reaches `max_line_bytes` (newline included) before its newline ends the
connection: `open` returns without answering it or reading further, and
nothing is logged. `max_line_bytes` must be a positive Integer
(`ArgumentError` otherwise). `open` also returns, without a backtrace, on
Ctrl-C.

## The server

```ruby
server = MCP::Server.new(
  name: "my_server",
  version: "1.0.0",       # default "0.1.0"
  title: "My Server",
  description: "What it does",
  website_url: "https://example.com",
  instructions: "How to use it",
  tools: [ExampleTool],
  prompts: [],
  resources: [],
  server_context: { "org_id" => 1 },
  validate_tool_call_arguments: true   # the default
)
answer = server.handle_json(message_text)
```

`handle_json` takes the text of one JSON-RPC message, or of a batch (an Array
of messages), and returns the text of the answer, or `""` when there is
nothing to answer (a notification, or a batch of notifications). As in
ruby-sdk, a batch is answered element by element, a single answer is returned
alone rather than in an Array, and an empty batch is `-32600`. It never
raises. `capabilities:` replaces the default capabilities Hash.

The server keeps no state of a connection. What ruby-sdk keeps per
connection (only that a second `initialize` is refused with `-32600`) lives
in an `MCP::ServerSession`: `MCP::ServerSession.new(server: server)` answers
`handle_json(text)` the same way, on that connection. The stdio transport
uses one per `open`.

## Tools

A tool is a subclass of `MCP::Tool`. The class body describes it with
`tool_name`, `title`, `description`, `input_schema`, `output_schema`,
`annotations` and `meta`, and `self.call(args, server_context)` runs it and
returns an `MCP::Tool::Response`. Without `tool_name`, the name is the
snake_case form of the class name.

```ruby
class AddTool < MCP::Tool
  tool_name "add"
  description "Adds two integers"
  input_schema(
    properties: { a: { type: "integer" }, b: { type: "integer" } },
    required: ["a", "b"]
  )
  output_schema(properties: { sum: { type: "integer" } }, required: ["sum"])
  annotations(read_only_hint: true, destructive_hint: false)

  def self.call(args, server_context)
    sum = args.int("a") + args.int("b")
    MCP::Tool::Response.new([MCP::Content::Text.new(sum.to_s)], structured_content: { sum: sum })
  end
end
```

`input_schema` and `output_schema` take keywords, as above, or one Hash
(Symbol or String keys), with any JSON Schema keywords (`type`, `items`,
`oneOf`, `additionalProperties`, ...). A schema JSON Schema refuses raises
`ArgumentError` ("Invalid JSON Schema: ..."; see
[Differences](#differences-from-ruby-sdk) for what is checked). `annotations`
takes the five keywords of `MCP::Tool::Annotations` (another key raises
`ArgumentError`) or an `MCP::Tool::Annotations`; the values are sent as given.

On `tools/call`, the arguments are checked against the input schema before the
tool runs, as ruby-sdk: a failure is answered with a result with
`isError: true` and the text `"Invalid arguments: ..."`, listing what is
wrong. `validate_tool_call_arguments: false` on `MCP::Server.new` turns this
off (it takes only `true` or `false`); missing required arguments are reported
either way.

Upgrading from 0.1.0: validation is on by default, so a call 0.1.0 ran is refused
when its arguments do not match the schema. With `AddTool` above, a client
that sends `{"a": "25", "b": 1}` (0.1.0's `args.int("a")` read `"25"` as 25) is
now answered ``Invalid arguments: value at `/a` is not an integer``. Fix the
schema to say what clients send (`type: ["integer", "string"]`), or keep 0.1.0's
behavior with `MCP::Server.new(..., validate_tool_call_arguments: false)`.

`MCP::Tool::Response.new(content = nil, error: false, structured_content: nil)`:
pass `error: true` (read as a boolean) for a failure the model should read.
When no content is given and `structured_content` is not a Hash, the answer
also carries it as JSON text in `content`, for clients that read only that.

A tool can also be a block, registered on a server:

```ruby
server.define_tool(name: "shout", description: "Upcases text",
                   input_schema: { properties: { text: { type: "string" } }, required: ["text"] }) do |args, server_context|
  MCP::Tool::Response.new([{ type: "text", text: args.str("text").upcase }])
end
```

`MCP::Tool.define(name: ...) { |args, server_context| ... }` builds the same
thing without a server, to pass in `tools:`. It returns an `MCP::Tool::Defined`,
which answers the readers of a tool class (`tool_name`, `title`,
`description`, `input_schema`, `output_schema`, `annotations`, `meta`);
its `to_h` is a copy.

To leave a `define_tool`, `define_prompt` or `define_resource` block early,
use `next value`. `return value` works too when the block is written in a
method that has returned by the time the tool runs (a `build_server` method,
say); written at the top level of a script, or in a method still running
while the server answers, `return` keeps Ruby's meaning for a block (see
[Differences](#differences-from-ruby-sdk)).

If a required argument is missing, the answer is a result with
`isError: true`. If a tool raises, the client gets `-32603 Internal error`
without the exception's message, which is written to `$stderr`; a
`MCP::Server::RequestError` it raises (such as `ResourceNotFoundError`) is
answered with its own code, message and data, as ruby-sdk.

## Prompts

A prompt is a subclass of `MCP::Prompt`; `self.template(args, server_context)`
returns an `MCP::Prompt::Result`.

```ruby
class Greeting < MCP::Prompt
  description "Greets someone"
  arguments([MCP::Prompt::Argument.new(name: "name", description: "Who to greet", required: true)])

  def self.template(args, server_context)
    MCP::Prompt::Result.new(
      description: "A greeting",
      messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new("Hello, " + args.str("name")))]
    )
  end
end

server = MCP::Server.new(name: "my_server", prompts: [Greeting])

server.define_prompt(name: "plain") do |args, server_context|
  MCP::Prompt::Result.new(
    messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new("Hi"))]
  )
end
```

The server answers `prompts/list` and `prompts/get`. A missing required
argument is answered with `-32602`, and a template that raises with `-32603`
(the exception's message goes to `$stderr` only).

## Resources

A resource is listed with `MCP::Resource` (its `uri` and `name` are required:
nil raises `ArgumentError` at registration), and read through one handler
that gets the request's params as an `MCP::Args` (`params.str("uri")`) and
returns an Array of `MCP::Resource::TextContents`, or of Hashes in wire form
(`{ uri: uri, mimeType: "text/plain", text: "..." }`):

```ruby
rows = MCP::Resource.new(uri: "db://rows", name: "rows", description: "All rows", mime_type: "text/plain")
server = MCP::Server.new(name: "my_server", resources: [rows])

server.resources_read_handler do |params, server_context|
  uri = params.str("uri")
  raise MCP::Server::ResourceNotFoundError, uri unless uri == "db://rows"

  [MCP::Resource::TextContents.new(uri: uri, text: "row 1\nrow 2", mime_type: "text/plain")]
end
```

Raise `MCP::Server::ResourceNotFoundError` for a URI the handler does not know
(`ResourceNotFoundError.new(uri, params)`, as in ruby-sdk, works too).

A single resource can also be defined, and listed, with a block that takes the
URI and returns its text, an `MCP::Resource::TextContents`, a Hash in wire
form, or an Array of those two:

```ruby
server.define_resource(uri: "file:///readme", name: "readme", mime_type: "text/markdown") do |uri, server_context|
  "# Read me"
end
```

The server answers `resources/list`, `resources/read` and
`resources/templates/list` (always an empty list).

## Behind HTTP

There is no HTTP server transport class: give the request body to `handle_json`. With
[spinel-http](https://github.com/saeki-mototsune/spinel-http), a handler can
look like this (answer 202 with an empty body when there is nothing to say).
Add it to your `spin.toml` beside `mcp`:

```toml
[dependencies]
spinel-http = { git = "https://github.com/saeki-mototsune/spinel-http", ref = "v0.4.0" }
```

```ruby
require "spinel-http"
require "mcp"

class McpHandler < SpinelHttp::HttpHandler
  def initialize(mcp)
    @mcp = mcp
  end

  def call(request)
    response = SpinelHttp::Response.new
    if request.method != "POST"
      response.status = 405
      return response
    end

    answer = @mcp.handle_json(request.body)
    if answer.empty?
      response.status = 202
    else
      response.content_type = "application/json"
      response.body = answer
    end
    response
  end
end

mcp = MCP::Server.new(name: "my_server")
SpinelHttp::Server.new(McpHandler.new(mcp), port: 8080).run
```

This is a sketch: authentication, `Origin` checks and the rest of the HTTP
side are up to the application.

`handle_json` keeps nothing of a request on the server, so the handler threads
may share one `MCP::Server`. Without an `MCP::ServerSession`, nothing is kept
of the connection either, so a second `initialize` is answered like the first;
keep a `ServerSession` per MCP session (and call its `handle_json`) for
ruby-sdk's refusal. Its `server_context` is fixed at `Server.new` and
read-only: there is no writer, and a tool cannot tell which request it is
answering. When the answer depends on who is asking (a bearer token naming an
organization, say), build the server for that caller. Building one is cheap
(a few Hashes), so a server per request is fine; or keep one per organization
and build it the first time that organization is seen.

```ruby
def build_server(org_id)
  server = MCP::Server.new(name: "my_server", server_context: { "org_id" => org_id },
                           capabilities: { "tools" => {} })
  server.define_tool(name: "list_projects", input_schema: { "properties" => {} }) do |args, server_context|
    org = MCP::J.int(MCP::J.obj(server_context)["org_id"])
    MCP::Tool::Response.new([{ "type" => "text", "text" => "projects of org " + org.to_s }])
  end
  server
end

# In the handler, after the bearer token was checked and mapped to an org id:
answer = build_server(org_id).handle_json(request.body)
```

## Client

`MCP::Client.new(transport: transport, max_pages: 1000)` talks to an MCP server
over a transport: `MCP::Client::Stdio` or `MCP::Client::HTTP`. It speaks the
`initialize` lifecycle (protocol versions 2025-11-25, 2025-06-18, 2025-03-26
and 2024-11-05).

### Stdio

This program spawns the Quick Start server, lists its tools and calls one. It
is `examples/client`, built and run in CI: build `examples/stdio`, then
`spin build && build/bin/client` in `examples/client`.

```ruby
require "mcp"

# The server to spawn: the examples/stdio binary, or the path given.
transport = MCP::Client::Stdio.new(command: ARGV[0] || "../stdio/build/bin/stdio", read_timeout: 10)
client = MCP::Client.new(transport: transport)

begin
  client.connect
  client.tools.each { |tool| puts MCP::J.str(tool.name) }

  response = client.call_tool(name: "example_tool", arguments: { message: "Hello" })
  MCP::J.array(MCP::J.obj(response["result"])["content"]).each do |item|
    puts MCP::J.str(MCP::J.obj(item)["text"])
  end
ensure
  transport.close
end
```

`MCP::Client::Stdio.new(command:, args: [], env: nil, inherit_env: false,
read_timeout: nil, max_line_bytes: 4 * 1024 * 1024)` spawns the server on
`connect`. The server gets only a few variables of your environment (`HOME`,
`PATH` and the like) plus `env:`, unless `inherit_env: true`; its stderr is
discarded. `read_timeout` (seconds) bounds the wait for each answer; without
it a silent server blocks the call.

### HTTP

`require "mcp"` does not load the HTTP transport: add
`require "mcp/client/http"` after it. For an `https` URL a Spinel program also
needs `require "openssl"`, which links the system libssl.

```ruby
require "mcp"
require "mcp/client/http"
require "openssl" # for https URLs

transport = MCP::Client::HTTP.new(
  url: "https://example.com/mcp",
  headers: { "Authorization" => "Bearer " + ENV["MCP_TOKEN"].to_s },
  read_timeout: 30
)
client = MCP::Client.new(transport: transport)

begin
  client.connect(client_info: { name: "my_client", version: "1.0.0" })
  client.tools.each { |tool| puts MCP::J.str(tool.name) }
  client.call_tool(name: "example_tool", arguments: { message: "Hello" })
rescue MCP::Client::ServerError => e
  $stderr.puts "server error " + MCP::J.int(e.code).to_s + ": " + e.message
rescue MCP::Client::SessionExpiredError
  $stderr.puts "session expired: connect again"
rescue MCP::Client::RequestHandlerError => e
  $stderr.puts e.message + " (" + e.error_type.to_s + ")"
ensure
  transport.close
end
```

`MCP::Client::HTTP.new(url:, headers: {}, max_message_bytes: 4 * 1024 * 1024,
read_timeout: nil, open_timeout: nil)` POSTs each message to `url` and reads a
JSON or SSE answer. It keeps the session id the server gives, and `close` ends
the session with a DELETE. Without the two timeouts, net/http's defaults
apply.

### Calls

| Call | Returns |
|---|---|
| `connect(client_info: nil, protocol_version: nil, capabilities: {})` | the server's InitializeResult (a Hash); a second call returns it again |
| `ping` | the empty result Hash |
| `tools` | every tool, as `MCP::Client::Tool` (`name`, `title`, `description`, `input_schema`, `output_schema`, `annotations`, `icons`, `execution`, `meta`) |
| `prompts`, `resources`, `resource_templates` | every item, as the parsed Hashes |
| `list_tools(cursor: nil)`, `list_prompts`, `list_resources`, `list_resource_templates` | one page: the items, `next_cursor`, `meta`, `ttl_ms`, `cache_scope` |
| `call_tool(name: nil, tool: nil, arguments: nil)` | the whole JSON-RPC response; the tool's result is `response["result"]` |
| `read_resource(uri:)` | the Array of contents |
| `get_prompt(name:, arguments: nil)` | the result Hash (`description`, `messages`) |

`server_info`, `protocol_version`, `server_capabilities`, `instructions` and
`connected?` tell what the handshake gave. The client has no `close`: call
`transport.close`. The all-pages methods follow `nextCursor`, stop at a cursor
already seen, and raise `PaginationLimitError` past `max_pages` pages. Values
read from the server are parsed JSON with String keys; under Spinel narrow
them with `MCP::J`.

### Errors

All of these are under `MCP::Client`.

- `ServerError`: the server answered with a JSON-RPC error (`code`, `data`). A
  tool that fails is not one: it is a result with `"isError": true`.
- `RequestHandlerError`: no usable answer (the server could not be spawned,
  exited or timed out; an HTTP error status or network failure; a failed
  handshake). It has `error_type`, `original_error` and `request`, a Hash that
  is `{}` when spawning or writing to the server failed, the server process had
  exited, or the HTTP `close` failed; has only `"method"` for a refused
  handshake (an error answer, a missing result, an unsupported version) and a
  failed HTTP `send_notification`; and otherwise has `"method"` and
  `"params"`.
- `SessionExpiredError`, a `RequestHandlerError`: HTTP 404 for a request with a
  session id. `connect` again to start a new session.
- `ValidationError`: the answer's `result` is not an object where one is
  needed.
- `PaginationLimitError`: see above.

Caller mistakes raise `ArgumentError` (a bad option, `call_tool` without
`name:` or `tool:`, `protocol_version: "2026-07-28"`). Over stdio, a request
made before `connect` raises `RuntimeError`, and arguments JSON cannot write
(`Float::NAN`) raise `JSON::GeneratorError`, both as ruby-sdk; over HTTP the
latter is a `RequestHandlerError`.

## Differences from ruby-sdk

- A tool is `call(args, server_context)`, both positional, not
  `call(message:, server_context:)` keywords. `args` is an `MCP::Args` with
  typed accessors. The same goes for `Prompt.template(args, server_context)`
  and the `define_tool` and `define_prompt` blocks, which take
  `(args, server_context)`. The argument names come from JSON at run time, so
  they cannot become typed keywords under Spinel.
- A `define_resource` block takes `(uri, server_context)`. It may return a
  `TextContents`, a Hash, an Array of them, or anything else, which is sent as
  one text (its `to_s`, with the resource's mimeType): a String or a number is
  therefore answered where ruby-sdk answers `-32603`, and `nil` is the text
  `""` where ruby-sdk sends `[{}]`. An Array holding anything but a
  `TextContents` or a Hash (`[nil]`, say) is `-32603`, where ruby-sdk sends
  `[{}]` for `[nil]`. `TextContents.new` does not require `mime_type:`.
- ruby-sdk turns a `define_tool` / `define_prompt` / `define_resource` block
  into a method, so `return` in it returns its value and `self` in it is the
  tool (prompt, resource) class. Neither can be done for a block under
  Spinel (`instance_exec` would set `self`, but the Spinel release, 2026.11.29,
  miscompiles it): here `self` is that of the code that wrote the block, and `return`
  gives the block's value only when it reaches the call as a LocalJumpError,
  that is when the method that wrote the block has returned (CRuby and Spinel
  alike). At the top level of a script CRuby ends the script and Spinel gives
  the value; in a method still running, both return from that method. Use
  `next value` to leave such a block early. (A `return` in a `define_prompt`
  block therefore works here where ruby-sdk answers `-32603`.)
- A `resources_read_handler` block takes `(params, server_context)`, where
  `params` is an `MCP::Args` (`params.str("uri")`, not `params[:uri]`).
- `resources/read` tries a `define_resource` block for the URI first, then the
  `resources_read_handler`.
- `Tool.define` and `Prompt.define` return instances (`MCP::Tool::Defined`,
  `MCP::Prompt::Defined`), not classes.
- Content items are Hashes with String keys (`{ "type" => "text", ... }`) or
  `MCP::Content::Text`. Symbol-keyed Hashes are accepted and converted.
- There is no HTTP transport class for the server; `handle_json` is the
  integration point.
- In a batch, a result too deeply nested to write fails that item alone
  (`-32603` with its id), where ruby-sdk fails the whole batch with one
  `-32603` without an id; a result that only just fits on its own also fits in
  a batch.
- `validate_tool_call_arguments` is a keyword of `MCP::Server.new`, fixed
  there; ruby-sdk sets it on `MCP::Configuration`, which has a writer.
- Schemas are checked, at definition and on `tools/call`, by a validator of
  this library that knows these keywords: `type`, `enum`, `const`, `required`,
  `properties`, `additionalProperties`, `patternProperties`, `items`,
  `prefixItems`, `minItems`, `maxItems`, `uniqueItems`, `minLength`,
  `maxLength`, `pattern`, `minimum`, `maximum`, `exclusiveMinimum`,
  `exclusiveMaximum`, `multipleOf`, `minProperties`, `maxProperties`,
  `anyOf`, `oneOf`, `allOf`, `not`, `$ref` (within the document), `$defs` and
  `definitions`. Its messages are ruby-sdk's (json_schemer's).
- Every other keyword is ignored, where ruby-sdk checks it: `if` / `then` /
  `else`, `dependentRequired`, `dependentSchemas`, `dependencies`, `contains`,
  `minContains`, `maxContains`, `propertyNames`, `unevaluatedItems`,
  `unevaluatedProperties`, `$dynamicRef`, `$anchor` and `$id` (a `$ref` is
  always read from the root of the schema). A `$schema` inside a subschema
  does not change the dialect. (`format` is not checked on arguments by either.)
  At definition, a wrong-shaped value of a keyword not listed above (`title: 5`,
  say) is accepted, where ruby-sdk refuses it.
- A number too large for a Float (`1e400`) is simply not an `integer`, where
  ruby-sdk fails while validating arguments (and answers `-32603`).
- A `$ref` cycle that does not move into the value (`{"$ref": "#"}`, two
  `$defs` naming each other), or more than 50 `$ref`s in a row, checks nothing
  at that point, so under `not` it reads as a match; ruby-sdk recurses until
  the stack runs out.
- As in ruby-sdk, `anyOf`, `allOf` and `oneOf` check every branch, so a
  schema with two or more branches that each recurse into the value
  (`{"anyOf": [{"items": {"$ref": "#"}}, {"items": {"$ref": "#"}}]}`) costs
  about 2^depth on arguments nested depth deep (at most 100, JSON's limit on
  a request). Let one branch recurse.
- Numbers are compared exactly only between two Integers, otherwise as
  Floats; `multipleOf` with a divisor of more than 17 significant digits uses
  Float division.
- A value quoted inside a message is written as Ruby 3.3's `inspect` writes it
  in a UTF-8 locale (`{"a"=>1}`, where ruby-sdk on Ruby 3.4 or later writes
  `{"a" => 1}`); unassigned code points are not escaped.
- A `pattern` that is not a String raises `ArgumentError` here and `TypeError`
  in ruby-sdk.
- Regular expressions (`pattern` and `patternProperties` names) are Ruby's,
  rewritten for ECMA-262's `^`, `$`, `.`, `\s` and `\b`; a lookbehind holding
  `$` is only approximated, and in a lookbehind `\b` and `\B` are the
  engine's (not ASCII).
  - Syntax Ruby has and ECMA-262 does not (`(?i)`, `(?>...)`, `a++`, `(?#...)`,
    `\A`, `\z`, `\Z`, `\h`, `\a`, `\e`, `[[:alpha:]]`, `[a&&b]`, ...) is
    accepted here, with Ruby's meaning; ruby-sdk refuses the schema.
  - The names `[a-\d]` and `\u{110000}` are refused here and accepted by
    ruby-sdk.
  - Spinel's engine differs from CRuby's. Under Spinel some patterns CRuby
    refuses are accepted (broken `\c`, `\C-` and `\M-` escapes), and a name
    `[]` or `[^]` is refused. A Unicode property the engine lacks (Spinel
    2026.11.29 has no scripts: `\p{Hiragana}`, `\p{Han}`, `\p{Greek}`, ...),
    in a `pattern` or a `patternProperties` name, refuses the schema at
    definition, where ruby-sdk accepts it; for a `pattern` the reason is the
    engine's (`character property {Greek} is not supported`), as it is for an
    unknown `\p{...}`, which CRuby words otherwise.
  - The rewriting of `.`, `$`, `^`, `\s` and `\S` also applies right after
    `\C-`: `\C-.` matches something else than in ruby-sdk (`"\u000e"` is
    valid there and not here); `\C-\s`, `\C-\S` and `\c\s` are accepted here
    and refused by ruby-sdk; under CRuby `\C-$` and `\C-^` are refused, which
    ruby-sdk accepts.
  - The message for a `pattern` that does not compile can differ when it is
    broken in unusual ways (an empty class `[]`, a cut-off `\c` or `\M`
    escape, ...).
- `MCP::Server#handle_json` alone keeps no connection state, so it answers a
  second `initialize`; `MCP::ServerSession#handle_json` (used by the stdio
  transport) refuses it, as ruby-sdk's session does.
- On Ctrl-C, the stdio transport's `open` just returns (a library should not
  end its host); ruby-sdk prints "Exiting..." and exits with status 130. An
  over-long line ends the connection as in ruby-sdk, but is not reported to any
  exception reporter.
- The stdio transport sets UTF-8 on the process's standard streams (`STDIN`
  and `STDOUT`) when it serves them; a stream passed as `input:` or
  `output:` keeps its encoding.

Not included in the server: OAuth, Streamable HTTP sessions and SSE, tasks,
skills, apps, elicitation, sampling, roots, completions, progress,
cancellation, subscriptions, pagination, instrumentation, and `MCP.configure`.

## Client differences from ruby-sdk

- What a transport may leave out (`connect`, `connected?`, `server_info`,
  `protocol_version`) is looked up with `method_defined?` on its class, not
  `respond_to?`: a transport that supplies one of them only as a singleton
  method or through `method_missing` is treated as lacking it.
- The default `clientInfo.version` in `initialize` is this library's
  `MCP::VERSION` (0.2.0), where ruby-sdk sends its own (1.14.0).
- An object or array `protocolVersion` from the server is written as JSON in
  the error message, not as Ruby's `inspect`.
- Only the `initialize` lifecycle. `connect` has no `mode:` and does not probe
  `server/discover` first (ruby-sdk's default is `:auto`, which does).
  `protocol_version: "2026-07-28"` raises `ArgumentError`.
- `MCP::Client::HTTP` needs `require "mcp/client/http"` after
  `require "mcp"`, so that other programs do not compile net/http. Under
  Spinel, https also needs `require "openssl"`.
- HTTP uses net/http, not Faraday: there is no customizer block, the
  `User-Agent` is net/http's (`headers:` can set it), and `read_timeout:` and
  `open_timeout:` are keywords of `HTTP.new` that ruby-sdk does not have.
- HTTP requests say `Accept-Encoding: identity`, so answers are not
  compressed (ruby-sdk accepts gzip and deflate).
- No proxy support under Spinel (its net/http has none).
- Stdio starts the server with `Process.spawn` and `IO.pipe`, not `Open3`
  (the Spinel release has no `IO.popen`). Any error while starting it is a
  `RequestHandlerError` (ruby-sdk wraps only `ENOENT`, `EACCES` and
  `ENOEXEC`).
- Stdio `close`, after it has had to send `KILL`, also waits (up to 2 s) to
  reap the server.
- Stdio sends one request at a time: a request from another thread waits for
  the one in flight, and its `read_timeout` starts at its turn. ruby-sdk keeps
  several in flight.
- What a server asks of the client depends on the transport, and there are no
  handlers to register. Stdio answers `ping` and leaves other requests
  unanswered, as ruby-sdk. HTTP answers `ping` and refuses the rest with
  `-32601`. Server notifications are ignored.
- Over HTTP, when the server answers `call_tool` with 202 or an empty body,
  the result is `{}` (ruby-sdk: `nil`); `ping` then raises `ValidationError`
  (ruby-sdk: `NoMethodError`).
- `RequestHandlerError#request` has String keys (ruby-sdk: Symbol keys).
- `original_error` is not a Faraday error: an HTTP error status gives
  `MCP::Client::HTTP::StatusError` (with `status`), a network failure the
  net/http or socket exception.
- HTTP `close` returns `nil`. A DELETE that fails (other than 404 or 405)
  raises `RequestHandlerError`; the session is cleared either way.
- HTTP wraps a request JSON cannot write in `RequestHandlerError` (ruby-sdk
  lets `JSON::GeneratorError` through).
- A stream that ends without the response raises `RequestHandlerError`; it is
  not resumed (SEP-1699), and no GET stream is opened to listen for server
  messages.
- `Mcp-Name` is not taken from `taskId`, and no `Mcp-Param-*` headers are
  sent (both belong to features not included).
- A server error without a String message has the message `""`.

Not included in the client: OAuth, tasks, multi round-trip requests
(`input_required`), elicitation, sampling, roots, completion, skills,
cancellation, progress tokens, request `_meta` (`meta:`), `discover` and
`server_implementation`.

## Spinel notes

- Read arguments through `MCP::Args`: `str(key)`, `int(key)`, `float(key)`,
  `bool(key)`, `obj(key)`, `array(key)`, `key?(key)`, `keys`, `to_h` and
  `[](key)`, with a String or Symbol key. Each typed accessor returns one
  type whatever the client sent: a missing or wrong-typed value reads as
  `""`, `0`, `0.0`, `false`, `{}` or `[]`, so use `key?` to tell absent apart.
  A String it returns may be changed (it is never a frozen literal).
- `int` (and `MCP::J.int`) keeps Integers of at most 18 digits, and Strings
  of at most 18 decimal digits; a larger number reads as `0` (the limit leaves
  room for arithmetic that CRuby and Spinel answer alike). Keep larger ids as
  Strings.
- `server_context` is passed to every tool and prompt call unchanged. Narrow
  it to the type you expect before using it, for example
  `MCP::J.int(MCP::J.obj(server_context)["org_id"])` (an org id of at most 18
  digits; use `MCP::J.str` for a larger one).
- Spinel 2026.12.22 cannot compile `respond_to?` on a value that may hold
  objects of more than one class (`internal error: a presence test reads the
  version cell ...`). `MCP::Client` therefore asks `method_defined?` of the
  transport's class, so a program may use both client transports
  (`test/client_both.rb`) on 2026.11.29 and 2026.12.22. In your own code,
  prefer `obj.class.method_defined?(:name)` over `obj.respond_to?(:name)`
  where `obj` may be of several classes.
- Spinel 2026.12.22's `String#start_with?` is false when the byte after the
  prefix continues a UTF-8 character (`"a\x82".start_with?("a")`); CRuby
  says true. Compare `.b` copies when the string may hold such bytes.

## Development

```console
$ spin test
$ ruby script/check-standalone
```

The tests compare the Spinel build with snapshots taken under CRuby.

## License

See [LICENSE](LICENSE).
