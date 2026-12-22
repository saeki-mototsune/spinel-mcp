require "mcp"

server = MCP::Server.new(name: "plain")

[
  "not json",
  "",
  "[]",
  '[{"jsonrpc":"2.0","id":1,"method":"ping"}]',
  "3",
  "null",
  '{"id":1,"method":"ping"}',
  '{"jsonrpc":"1.0","id":"x","method":"ping"}',
  '{"jsonrpc":"2.0","id":null,"method":"ping"}',
  '{"jsonrpc":"2.0","id":1.5,"method":"ping"}',
  '{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}',
  '{"jsonrpc":"2.0","id":3,"method":5}',
  '{"jsonrpc":"2.0","id":3}',
  '{"jsonrpc":"2.0","id":4,"method":"rpc.discover"}',
  '{"jsonrpc":"2.0","id":5,"method":"ping","params":"x"}',
  '{"jsonrpc":"2.0","method":"ping","params":"x"}',
  '{"jsonrpc":"2.0","id":"abc","method":"ping"}',
  '{"jsonrpc":"2.0","id":0,"method":"ping","params":[]}',
  '{"jsonrpc":"2.0","id":-12,"method":"ping","params":null}',
  '{"jsonrpc":"2.0","method":"notifications/initialized"}',
  '{"jsonrpc":"2.0","id":6,"method":"notifications/initialized"}',
  '{"jsonrpc":"2.0","method":"ping"}',
  '{"jsonrpc":"2.0","method":"nope"}',
  '{"jsonrpc":"2.0","id":7,"result":{}}',
  '{"jsonrpc":"2.0","id":8,"error":{"code":1,"message":"m"}}',
  '{"jsonrpc":"2.0","id":2,"method":"nope"}',
  '{"jsonrpc":"2.0","id":2,"method":"prompts/nope"}',
  '{"jsonrpc":"2.0","id":9,"method":"logging/setLevel","params":{"level":"info"}}',
  '{"jsonrpc":"2.0","id":10,"method":"logging/setLevel","params":{"level":"loud"}}',
  '{"jsonrpc":"2.0","id":11,"method":"logging/setLevel"}',
  '{"jsonrpc":"2.0","id":12,"method":"tools/list"}',
  '{"jsonrpc":"2.0","id":13,"method":"tools/list","params":{}}'
].each do |text|
  puts server.handle_json(text)
end

def initialize_text(id, version)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"initialize","params":{"protocolVersion":"' + version +
    '","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}'
end

full = MCP::Server.new(
  name: "full", version: "1.2.3", title: "T", description: "D",
  website_url: "https://x", instructions: "I"
)
["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05", "1999-01-01"].each_with_index do |v, i|
  puts full.handle_json(initialize_text(i + 1, v))
end

puts server.handle_json(initialize_text(20, "2025-06-18"))

[
  '{"jsonrpc":"2.0","id":21,"method":"initialize"}',
  '{"jsonrpc":"2.0","id":22,"method":"initialize","params":{"capabilities":{},"clientInfo":{"name":"c","version":"1"}}}',
  '{"jsonrpc":"2.0","id":23,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"c","version":"1"}}}',
  '{"jsonrpc":"2.0","id":24,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"c"}}}'
].each do |text|
  puts full.handle_json(text)
end

narrow = MCP::Server.new(name: "narrow", capabilities: { "tools" => {} })
puts narrow.handle_json(initialize_text(30, "2025-11-25"))
puts narrow.handle_json('{"jsonrpc":"2.0","id":31,"method":"tools/list"}')
puts narrow.handle_json('{"jsonrpc":"2.0","id":32,"method":"logging/setLevel","params":{"level":"info"}}')

symbols = MCP::Server.new(name: "symbols", capabilities: { logging: {} })
puts symbols.handle_json(initialize_text(40, "2025-11-25"))
puts symbols.handle_json('{"jsonrpc":"2.0","id":41,"method":"tools/list"}')

# Strings that are not valid UTF-8, as ruby-sdk's JsonRpcHandler answers
# them: an id is refused and left out, a method name is refused with the id,
# an error text quoting one is scrubbed, and a result that cannot be written
# is Internal error with the id and no data.
class EchoTool < MCP::Tool
  input_schema(properties: { message: { type: "string" } }, required: ["message"])

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
  end
end

echo = MCP::Server.new(name: "echo", tools: [EchoTool])
[
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"\xFF\xFE\"}}",
  "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo_tool\",\"arguments\":{\"message\":\"\xC3\"}}}",
  "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"\xFF\"}",
  "{\"jsonrpc\":\"2.0\",\"id\":\"\xFF\",\"method\":\"ping\"}",
  "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"no\xFF\"}",
  '{"jsonrpc":"2.0","id":5,"method":"ping"}'
].each do |text|
  puts echo.handle_json(text)
end

puts MCP::Server::PROTOCOL_VERSIONS.join(",")
puts MCP::Server::LATEST_PROTOCOL_VERSION
puts server.tools.size
