require "mcp"
require "stringio"

# JSON-RPC batches, answered as ruby-sdk's JsonRpcHandler does.
server = MCP::Server.new(name: "batch")
# A result that JSON cannot write.
server.define_tool(name: "bad_bytes") do |args, ctx|
  MCP::Tool::Response.new([{ "type" => "text", "text" => "bad \xff" }])
end

PING = '{"jsonrpc":"2.0","id":1,"method":"ping"}'
NOTE = '{"jsonrpc":"2.0","method":"notifications/initialized"}'

def init_text(id)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}'
end

def show(server, text)
  puts text
  puts "=> " + server.handle_json(text).to_s
end

puts "-- empty, one answer (not in an array), none"
show(server, "[]")
show(server, "[" + PING + "]")
show(server, "[" + PING + "," + NOTE + "]")
show(server, "[" + NOTE + "]")
show(server, "[" + NOTE + "," + NOTE + "]")

puts "-- several answers, in order; a repeated id is answered twice"
show(server, "[" + PING + "," + PING + "]")
show(server, "[" + PING + ',5,{"jsonrpc":"2.0","id":2,"method":"nope"}]')

puts "-- elements that are not request objects"
show(server, "[5]")
show(server, '[null,[],"x",{}]')
show(server, "[[" + PING + "]]")

puts "-- invalid notifications are answered, without an id"
show(server, '[{"jsonrpc":"2.0","method":"nope"},{"jsonrpc":"1.0","method":"x"},{"jsonrpc":"2.0","id":null,"method":"ping"}]')

puts "-- a client's response is an invalid request, alone or in a batch"
[
  '{"jsonrpc":"2.0","id":7,"result":{}}',
  '{"jsonrpc":"2.0","id":8,"error":{"code":1,"message":"m"}}',
  '{"jsonrpc":"2.0","result":{}}',
  '{"jsonrpc":"2.0","id":null,"result":{}}',
  '{"id":9,"result":{}}',
  '[{"jsonrpc":"2.0","id":7,"result":{}}]',
  '[{"jsonrpc":"2.0","id":7,"result":{}},' + PING + ']'
].each { |text| show(server, text) }

puts "-- a result that cannot be written fails alone"
show(server, '[{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"bad_bytes"}},' + PING + "]")

puts "-- invalid arguments, a notification, a non-object, a client's response and a ping in one batch"
server.define_tool(name: "t", input_schema: { properties: { n: { type: "integer", multipleOf: 1 } }, required: ["n"] }) do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "ran" }])
end
show(server, '[{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"t","arguments":{"n":1.5}}},' + NOTE + ',5,{"jsonrpc":"2.0","id":8,"result":{}},{"jsonrpc":"2.0","id":9,"method":"ping"}]')

puts "-- a session is initialized once, within a batch too"
session = MCP::ServerSession.new(server: server)
puts session.handle_json("[" + init_text(1) + "," + init_text(2) + "]")
puts session.handle_json("[" + init_text(3) + "," + PING + "]")

puts "-- over stdio a batch is answered on one line"
lines = [
  "[" + init_text(1) + "," + NOTE + "]",
  "[" + PING + "," + init_text(2) + "]",
  "[" + NOTE + "]",
  "[]",
  '{"jsonrpc":"2.0","id":7,"result":{}}',
  '[{"jsonrpc":"2.0","id":8,"error":{"code":1,"message":"m"}},' + PING + ']',
  PING
]
output = StringIO.new(+"")
MCP::Server::Transports::StdioTransport.new(server, input: StringIO.new(lines.join("\n") + "\n"), output: output).open
print output.string
