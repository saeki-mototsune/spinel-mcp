# spinel-mcp

A [Model Context Protocol](https://modelcontextprotocol.io) server library for
[Spinel](https://github.com/matz/spinel): package `mcp`, module `MCP`.

It is a subset port of the official
[MCP Ruby SDK](https://github.com/modelcontextprotocol/ruby-sdk) (gem `mcp`)
v1.14.0: the server half only (tools, prompts, resources, a JSON-RPC entry
point and the stdio transport). Names and the JSON on the wire follow
ruby-sdk; the differences are listed [below](#differences-from-ruby-sdk). It
also runs under CRuby, and needs nothing beyond the standard `json` library.

## Install

Once the package is published to spin-index:

```toml
[dependencies]
mcp = "~> 0.1"
```

Or straight from git:

```toml
[dependencies]
mcp = { git = "https://github.com/saeki-mototsune/spinel-mcp", ref = "v0.1.0" }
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
  server_context: { "org_id" => 1 }
)
answer = server.handle_json(message_text)
```

`handle_json` takes the text of one JSON-RPC message and returns the text of
the answer, or `""` when there is nothing to answer (a notification, or a
client's response). It never raises. `capabilities:` replaces the default
capabilities Hash.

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
[Differences](#differences-from-ruby-sdk) for what is checked). `annotations` takes the five keywords of
`MCP::Tool::Annotations` (another key raises `ArgumentError`) or an
`MCP::Tool::Annotations`.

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
URI and returns its text:

```ruby
server.define_resource(uri: "file:///readme", name: "readme", mime_type: "text/markdown") do |uri, server_context|
  "# Read me"
end
```

The server answers `resources/list`, `resources/read` and
`resources/templates/list` (always an empty list).

## Behind HTTP

There is no HTTP transport class: give the request body to `handle_json`. With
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

## Differences from ruby-sdk

- A tool is `call(args, server_context)`, both positional, not
  `call(message:, server_context:)` keywords. `args` is an `MCP::Args` with
  typed accessors. The same goes for `Prompt.template(args, server_context)`
  and the `define_tool` and `define_prompt` blocks, which take
  `(args, server_context)`. The argument names come from JSON at run time, so
  they cannot become typed keywords under Spinel.
- A `define_resource` block takes `(uri, server_context)` and returns a String.
- ruby-sdk turns a `define_tool` / `define_prompt` / `define_resource` block
  into a method, so `return` in it returns its value and `self` in it is the
  tool (prompt, resource) class. Neither can be done for a block under
  Spinel: here `self` is that of the code that wrote the block, and `return`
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
- There is no HTTP transport class; `handle_json` is the integration point.
- JSON-RPC batches are refused with `-32600 Invalid Request`.
- Arguments are not validated against the JSON Schema. The schema is
  advertised, and only missing required arguments are reported.
- A tool's schemas are checked against the JSON Schema metaschema, with
  ruby-sdk's messages, for these keywords only: `type`, `enum`, `required`,
  `properties`, `additionalProperties`, `patternProperties`, `items`,
  `prefixItems`, `minItems`, `maxItems`, `uniqueItems`, `minLength`,
  `maxLength`, `pattern`, `minimum`, `maximum`, `exclusiveMinimum`,
  `exclusiveMaximum`, `multipleOf`, `minProperties`, `maxProperties`,
  `anyOf`, `oneOf`, `allOf`, `not`, `$ref`, `$defs` and `definitions`.
  ruby-sdk checks every keyword. A `pattern` that is not a String raises
  `ArgumentError` here and `TypeError` in ruby-sdk. A `patternProperties`
  name using syntax Ruby has and ECMA-262 does not (`\Z`, `(?i)`, ...) is
  accepted here, and a name `[]` or `[^]` is refused under Spinel only. A
  Unicode property Spinel's engine lacks is not refused under Spinel. For a
  `pattern` that does not compile, the message can differ when the pattern
  is broken in unusual ways (an empty class `[]`, a cut-off `\c` or `\M`
  escape, ...).
- Annotation hints are read as booleans (`MCP::J.bool`); ruby-sdk
  sends what it was given.
- `MCP::Server#handle_json` alone keeps no connection state, so it answers a
  second `initialize`; `MCP::ServerSession#handle_json` (used by the stdio
  transport) refuses it, as ruby-sdk's session does.
- The stdio transport has no cap on the size of a line and no quiet Ctrl-C
  handling.
- The stdio transport sets UTF-8 on the process's standard streams (`STDIN`
  and `STDOUT`) when it serves them; a stream passed as `input:` or
  `output:` keeps its encoding.

Not included: the client, OAuth, Streamable HTTP sessions and SSE, tasks,
skills, apps, elicitation, sampling, roots, completions, progress,
cancellation, subscriptions, pagination, instrumentation, and `MCP.configure`.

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

## Development

```console
$ spin test
$ ruby script/check-standalone
```

The tests compare the Spinel build with snapshots taken under CRuby.

## License

See [LICENSE](LICENSE).
