require "mcp"
require "stringio"

# What the server writes to $stderr, printed at the end so the order is fixed.
captured = StringIO.new
$stderr = captured

class EchoTool < MCP::Tool
  description "Echoes the message"
  input_schema(properties: { message: { type: "string" } }, required: ["message"])
  annotations(read_only_hint: true)

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
  end
end

class Boom < MCP::Tool
  description "Always fails"

  def self.call(args, ctx)
    raise RuntimeError, "secret"
  end
end

class Pair < MCP::Tool
  input_schema(properties: { a: { type: "integer" }, b: { type: "integer" } }, required: ["a", "b"])

  def self.call(args, ctx)
    MCP::Tool::Response.new([MCP::Content::Text.new((args.int("a") + args.int("b")).to_s)], structured_content: { sum: args.int("a") + args.int("b") })
  end
end

server = MCP::Server.new(name: "tools", tools: [EchoTool, Boom, Pair], server_context: { "org" => 5 })
made = server.define_tool(name: "ctx", description: "reads the context") do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: MCP::J.str(MCP::J.obj(ctx)["org"]) }])
end
puts made.mcp_name

def call_text(id, params)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":' + params + "}"
end

puts server.handle_json('{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
[
  call_text(2, '{"name":"echo_tool","arguments":{"message":"日本語"}}'),
  call_text(3, '{"name":"echo_tool","arguments":{}}'),
  call_text(4, '{"name":"echo_tool"}'),
  call_text(5, '{"name":"pair","arguments":{"b":1}}'),
  call_text(6, '{"name":"pair","arguments":{"a":2,"b":3}}'),
  call_text(7, '{"name":"zz","arguments":{}}'),
  call_text(8, '{"arguments":{}}'),
  call_text(9, '{"name":"echo_tool","arguments":3}'),
  call_text(10, '{"name":"echo_tool","arguments":[]}'),
  call_text(11, '{"name":"echo_tool","arguments":null,"x":1}'),
  call_text(12, "[]"),
  '{"jsonrpc":"2.0","id":13,"method":"tools/call"}',
  call_text(14, '{"name":"boom","arguments":{}}'),
  '{"jsonrpc":"2.0","id":15,"method":"ping"}',
  call_text(16, '{"name":"ctx"}'),
  '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"boom"}}',
  call_text('"s-1"', '{"name":"echo_tool","arguments":{"message":"id"}}')
].each do |text|
  puts server.handle_json(text)
end

puts server.tools.keys.join(",")

begin
  MCP::Server.new(name: "d", tools: [EchoTool, EchoTool])
  puts "accepted"
rescue MCP::ToolNotUnique => e
  puts e.message
end

begin
  server.define_tool(name: "boom") { |args, ctx| MCP::Tool::Response.new([]) }
  puts "accepted"
rescue MCP::ToolNotUnique => e
  puts e.message
end

# A defined tool's block that raises is reported the same way.
server.define_tool(name: "fails") { |args, ctx| raise ArgumentError, "inner" }
puts server.handle_json(call_text(17, '{"name":"fails"}'))
puts server.handle_json('{"jsonrpc":"2.0","id":18,"method":"ping"}')

plain = MCP::Server.new(name: "p")
puts plain.handle_json('{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
puts plain.handle_json(call_text(2, '{"name":"echo_tool"}'))

puts "stderr:"
print captured.string

# A tool without a name is refused at registration, as ruby-sdk.
begin
  server.define_tool(description: "nameless") { |args, ctx| MCP::Tool::Response.new([]) }
  puts "accepted"
rescue ArgumentError => e
  puts e.message
end
begin
  MCP::Server.new(name: "n", tools: [MCP::Tool.define(description: "nameless")])
  puts "accepted"
rescue ArgumentError => e
  puts e.message
end
puts server.tools.key?("")
