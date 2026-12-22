require "mcp"
require "stringio"

# What the server writes to $stderr, printed at the end so the order is fixed.
captured = StringIO.new
$stderr = captured

# A value `levels` Hashes deep.
def nested(levels)
  x = MCP::J.empty_hash
  x["leaf"] = 1
  (levels - 1).times do
    n = MCP::J.empty_hash
    n["c"] = x
    x = n
  end
  x
end

server = MCP::Server.new(name: "limits")
# Deeper than JSON can write: StringKeys refuses it (it would recurse without
# end on a value that holds itself).
server.define_tool(name: "too_deep") do |args, ctx|
  MCP::Tool::Response.new([], structured_content: nested(120))
end
# A value that holds itself.
server.define_tool(name: "cyclic") do |args, ctx|
  h = { "a" => 1 }
  h["self"] = h
  MCP::Tool::Response.new([], structured_content: h)
end
# Shallow enough to convert, too deep once wrapped in the answer.
server.define_tool(name: "deep_answer") do |args, ctx|
  MCP::Tool::Response.new([], structured_content: nested(99))
end
server.define_tool(name: "fine") do |args, ctx|
  MCP::Tool::Response.new([], structured_content: nested(3))
end

def call_text(id, name)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":{"name":"' + name + '"}}'
end

puts "-- results too deep to write: Internal error with the id, no data"
puts server.handle_json(call_text(1, "too_deep"))
puts server.handle_json(call_text(2, "cyclic"))
puts server.handle_json(call_text(3, "deep_answer"))
puts server.handle_json(call_text(4, "fine"))

puts "-- the stdio transport goes on after them"
input = StringIO.new(call_text(5, "cyclic") + "\n" + '{"jsonrpc":"2.0","id":6,"method":"ping"}' + "\n")
output = StringIO.new(+"")
MCP::Server::Transports::StdioTransport.new(server, input: input, output: output).open
print output.string

puts "-- Integer ids up to 128 bits"
[
  '{"jsonrpc":"2.0","id":340282366920938463463374607431768211455,"method":"ping"}',
  '{"jsonrpc":"2.0","id":-340282366920938463463374607431768211455,"method":"ping"}',
  '{"jsonrpc":"2.0","id":340282366920938463463374607431768211456,"method":"ping"}',
  '{"jsonrpc":"2.0","id":-340282366920938463463374607431768211456,"method":"ping"}',
  '{"jsonrpc":"1.0","id":340282366920938463463374607431768211456,"method":"ping"}',
  '{"jsonrpc":"2.0","id":340282366920938463463374607431768211456}',
  '{"jsonrpc":"2.0","id":9223372036854775807,"method":"ping"}'
].each do |text|
  puts server.handle_json(text)
end

puts "-- an empty method name is sent back as data"
puts server.handle_json('{"jsonrpc":"2.0","id":7,"method":""}')

puts "stderr:"
print captured.string
