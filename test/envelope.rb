require "mcp"
require "stringio"

server = MCP::Server.new(name: "envelope")
server.define_tool(name: "5") { |args, ctx| MCP::Tool::Response.new([{ "type" => "text", "text" => "five" }]) }

puts "-- a tool name that is not a String names no tool"
[
  '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":5}}',
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":true}}',
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"5"}}'
].each { |text| puts server.handle_json(text) }

puts "-- _meta must be an object (or null) on every method"
[
  '{"jsonrpc":"2.0","id":10,"method":"ping","params":{"_meta":"x"}}',
  '{"jsonrpc":"2.0","id":11,"method":"tools/list","params":{"_meta":[1]}}',
  '{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"5","_meta":3}}',
  '{"jsonrpc":"2.0","id":13,"method":"prompts/list","params":{"_meta":true}}',
  '{"jsonrpc":"2.0","id":14,"method":"resources/read","params":{"uri":"x","_meta":"m"}}',
  '{"jsonrpc":"2.0","id":15,"method":"initialize","params":{"_meta":1}}',
  '{"jsonrpc":"2.0","id":16,"method":"ping","params":{"_meta":null}}',
  '{"jsonrpc":"2.0","id":17,"method":"ping","params":{"_meta":{"k":1}}}',
  '{"jsonrpc":"2.0","id":18,"method":"nope","params":{"_meta":"x"}}'
].each { |text| puts server.handle_json(text) }

narrow = MCP::Server.new(name: "narrow", capabilities: { "tools" => {} })
puts narrow.handle_json('{"jsonrpc":"2.0","id":19,"method":"prompts/list","params":{"_meta":"x"}}')

puts "-- list methods refuse array params"
[
  '{"jsonrpc":"2.0","id":20,"method":"tools/list","params":[]}',
  '{"jsonrpc":"2.0","id":21,"method":"prompts/list","params":[1]}',
  '{"jsonrpc":"2.0","id":22,"method":"resources/list","params":[]}',
  '{"jsonrpc":"2.0","id":23,"method":"resources/templates/list","params":[]}',
  '{"jsonrpc":"2.0","id":24,"method":"tools/list","params":null}',
  '{"jsonrpc":"2.0","id":25,"method":"tools/list","params":{}}',
  '{"jsonrpc":"2.0","id":26,"method":"ping","params":[]}'
].each { |text| puts server.handle_json(text) }

def init_text(id, version)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"initialize","params":{"protocolVersion":"' + version +
    '","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}'
end

puts "-- one session answers initialize once"
session = MCP::ServerSession.new(server: server)
puts session.initialized?
puts session.handle_json('{"jsonrpc":"2.0","id":30,"method":"initialize","params":{}}')
puts session.initialized?
puts session.handle_json(init_text(31, "2025-06-18"))
puts session.initialized?
puts session.handle_json(init_text(32, "2024-11-05"))
puts session.handle_json('{"jsonrpc":"2.0","id":33,"method":"initialize","params":[]}')
puts session.handle_json('{"jsonrpc":"2.0","id":34,"method":"ping"}')
puts session.server.name

puts "-- handle_json without a session: every message stands alone"
puts server.handle_json(init_text(35, "2025-06-18"))
puts server.handle_json(init_text(36, "2025-06-18"))

puts "-- over stdio, as ruby-sdk's transport"
input = StringIO.new(init_text(40, "2025-06-18") + "\n" + init_text(41, "2025-03-26") + "\n")
output = StringIO.new(+"")
MCP::Server::Transports::StdioTransport.new(server, input: input, output: output).open
print output.string
# A new open is a new connection.
output = StringIO.new(+"")
transport = MCP::Server::Transports::StdioTransport.new(server, input: StringIO.new(init_text(42, "2025-06-18") + "\n"), output: output)
transport.open
print output.string
