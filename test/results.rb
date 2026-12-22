require "mcp"
require "stringio"

# What the server writes to $stderr, printed at the end so the order is fixed.
captured = StringIO.new
$stderr = captured

puts "-- Tool::Response"
puts JSON.generate(MCP::Tool::Response.new(nil).mcp_result)
puts MCP::Tool::Response.new(nil).content_provided?
puts MCP::Tool::Response.new.content_provided?
puts MCP::Tool::Response.new([]).content_provided?
puts JSON.generate(MCP::Tool::Response.new([], error: nil).mcp_result)
puts MCP::Tool::Response.new([], error: nil).error?
puts JSON.generate(MCP::Tool::Response.new([], error: "yes").mcp_result)
puts MCP::Tool::Response.new([], error: "yes").error?

server = MCP::Server.new(name: "results")
server.define_tool(name: "nil_content") { |args, ctx| MCP::Tool::Response.new(nil) }
server.define_tool(name: "list") { |args, ctx| MCP::Tool::Response.new(structured_content: [1, 2]) }
server.define_tool(name: "text") { |args, ctx| MCP::Tool::Response.new(structured_content: "plain") }
server.define_tool(name: "number") { |args, ctx| MCP::Tool::Response.new(nil, structured_content: 3) }
server.define_tool(name: "given_empty") { |args, ctx| MCP::Tool::Response.new([], structured_content: [1]) }
server.define_tool(name: "given") do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "own" }], structured_content: [1])
end
server.define_tool(name: "object") { |args, ctx| MCP::Tool::Response.new(structured_content: { n: 1 }) }
server.define_tool(name: "error_nil") { |args, ctx| MCP::Tool::Response.new([], error: nil) }
server.define_tool(name: "not_found") { |args, ctx| raise MCP::Server::ResourceNotFoundError, "db://x" }
server.define_tool(name: "request_error") do |args, ctx|
  raise MCP::Server::RequestError.new(MCP::Server::INVALID_PARAMS, "Bad thing", "detail")
end

def call_text(id, name)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":{"name":"' + name + '"}}'
end

puts "-- tools/call"
%w[nil_content list text number given_empty given object error_nil not_found request_error].each_with_index do |name, i|
  puts server.handle_json(call_text(i + 1, name))
end

puts "-- Prompt::Result with Hash messages"
hashes = MCP::Prompt::Result.new(
  description: "d",
  messages: [
    { role: "user", content: { type: "text", text: "hi" } },
    { "role" => "assistant", "content" => { "type" => "text", "text" => "yo" } }
  ]
)
puts JSON.generate(hashes.mcp_h)
server.define_prompt(name: "hashes") do |args, ctx|
  MCP::Prompt::Result.new(messages: [{ role: "user", content: { type: "text", text: "from a Hash" } }])
end
puts server.handle_json('{"jsonrpc":"2.0","id":20,"method":"prompts/get","params":{"name":"hashes"}}')

puts "-- ResourceNotFoundError takes the request too; read handlers may return Hashes"
error = MCP::Server::ResourceNotFoundError.new("db://a", { uri: "db://a" })
puts error.message
reader = MCP::Server.new(name: "reader")
reader.resources_read_handler do |params, ctx|
  uri = params.str("uri")
  raise MCP::Server::ResourceNotFoundError.new(uri, params) if uri == "db://two"
  raise ArgumentError, "inner" if uri == "db://bad"

  [{ uri: uri, mimeType: "text/plain", text: "row" }, { "uri" => uri, "text" => "second" }]
end
%w[db://one db://two db://bad].each_with_index do |uri, i|
  puts reader.handle_json('{"jsonrpc":"2.0","id":' + (30 + i).to_s + ',"method":"resources/read","params":{"uri":"' + uri + '"}}')
end
contents = MCP::Server.new(name: "contents")
contents.resources_read_handler do |params, ctx|
  [MCP::Resource::TextContents.new(uri: params.str("uri"), text: "t", mime_type: "text/plain")]
end
puts contents.handle_json('{"jsonrpc":"2.0","id":40,"method":"resources/read","params":{"uri":"db://c"}}')

puts "stderr:"
print captured.string
