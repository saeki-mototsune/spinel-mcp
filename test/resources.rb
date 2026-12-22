require "mcp"
require "stringio"

captured = StringIO.new
$stderr = captured

rows = MCP::Resource.new(uri: "db://rows", name: "rows", description: "行", mime_type: "application/json")
server = MCP::Server.new(name: "resources", resources: [rows], server_context: { "org" => "組織" })
made = server.define_resource(uri: "file:///readme", name: "readme", title: "説明書", mime_type: "text/markdown") do |uri, ctx|
  "# 読んでね " + uri + " " + MCP::J.str(MCP::J.obj(ctx)["org"])
end
puts made.uri
server.define_resource(uri: "file:///plain", name: "plain") { |uri, ctx| "" }
server.define_resource(uri: "file:///fails", name: "fails") { |uri, ctx| raise ArgumentError, "inner" }
server.resources_read_handler do |params, ctx|
  uri = params.str("uri")
  raise MCP::Server::ResourceNotFoundError, uri unless uri.start_with?("db://")
  raise RuntimeError, "secret" if uri == "db://boom"

  [MCP::Resource::TextContents.new(uri: uri, text: "[1,2]", mime_type: "application/json"),
   MCP::Resource::TextContents.new(uri: uri + "/more", text: "続き " + MCP::J.str(MCP::J.obj(ctx)["org"]) + " " + params.str("extra"))]
end
puts server.resources.map { |r| r.uri }.join(",")

def read_text(id, params)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"resources/read","params":' + params + "}"
end

[
  '{"jsonrpc":"2.0","id":1,"method":"resources/list"}',
  read_text(2, '{"uri":"file:///readme"}'),
  read_text(3, '{"uri":"db://rows","extra":"追加"}'),
  read_text(4, '{"uri":"file:///plain"}'),
  read_text(5, '{"uri":"file:///nope"}'),
  read_text(6, "{}"),
  read_text(7, '{"uri":5}'),
  read_text(8, "[]"),
  '{"jsonrpc":"2.0","id":9,"method":"resources/read"}',
  read_text(10, '{"uri":"file:///fails"}'),
  read_text(11, '{"uri":"db://boom"}'),
  '{"jsonrpc":"2.0","id":12,"method":"ping"}',
  '{"jsonrpc":"2.0","id":13,"method":"resources/templates/list"}',
  '{"jsonrpc":"2.0","id":14,"method":"resources/templates/list","params":{}}',
  read_text('"s-1"', '{"uri":"file:///readme"}'),
  # Not valid UTF-8: the error text and data quoting it are scrubbed.
  read_text(15, "{\"uri\":\"file:///\xFF\"}")
].each do |text|
  puts server.handle_json(text)
end

puts "stderr:"
print captured.string

# A handler whose result is not an Array is answered as a handler that
# raises, and logged.
logged = StringIO.new
$stderr = logged
odd = MCP::Server.new(name: "odd")
odd.resources_read_handler do |params, ctx|
  MCP::Resource::TextContents.new(uri: params.str("uri"), text: "one")
end
puts odd.handle_json(read_text(16, '{"uri":"db://one"}'))
puts logged.string.start_with?("MCP resource db://one raised NoMethodError")

# Defined resources only: an unknown URI is not found.
only_defined = MCP::Server.new(name: "d")
only_defined.define_resource(uri: "file:///a", name: "a") { |uri, ctx| "a" }
puts only_defined.handle_json(read_text(1, '{"uri":"file:///b"}'))
puts only_defined.handle_json(read_text(2, '{"uri":"file:///a"}'))

# Listed resources only, nothing to read them: empty contents, as ruby-sdk.
listed = MCP::Server.new(name: "l", resources: [rows])
puts listed.handle_json(read_text(1, '{"uri":"db://rows"}'))
puts listed.handle_json('{"jsonrpc":"2.0","id":2,"method":"resources/list"}')

plain = MCP::Server.new(name: "p")
puts plain.handle_json('{"jsonrpc":"2.0","id":1,"method":"resources/list"}')

narrow = MCP::Server.new(name: "narrow", capabilities: { "tools" => {} })
puts narrow.handle_json('{"jsonrpc":"2.0","id":1,"method":"resources/list"}')
puts narrow.handle_json(read_text(2, '{"uri":"db://rows"}'))
puts narrow.handle_json('{"jsonrpc":"2.0","id":3,"method":"resources/templates/list"}')

# A define_resource block may answer contents itself, as ruby-sdk: a
# TextContents, a Hash in wire form, or an Array of them.
made_contents = MCP::Server.new(name: "c")
made_contents.define_resource(uri: "db://one", name: "one") do |uri, ctx|
  MCP::Resource::TextContents.new(uri: "db://x", text: "t", mime_type: "a/b")
end
made_contents.define_resource(uri: "db://two", name: "two", mime_type: "text/x") do |uri, ctx|
  [MCP::Resource::TextContents.new(uri: "db://x", text: "t"), MCP::Resource::TextContents.new(uri: "db://y", text: "u")]
end
made_contents.define_resource(uri: "db://empty", name: "empty") { |uri, ctx| [] }
made_contents.define_resource(uri: "db://hash", name: "hash") { |uri, ctx| { uri: "h", text: "v" } }
made_contents.define_resource(uri: "db://hashes", name: "hashes") { |uri, ctx| [{ "uri" => "h", "blob" => "AA==" }] }
made_contents.define_resource(uri: "db://mixed", name: "mixed") do |uri, ctx|
  ["s", MCP::Resource::TextContents.new(uri: "db://y", text: "u")]
end
logged = StringIO.new
$stderr = logged
["one", "two", "empty", "hash", "hashes", "mixed"].each do |n|
  puts made_contents.handle_json(read_text(1, '{"uri":"db://' + n + '"}'))
end
puts logged.string.start_with?("MCP resource db://mixed raised TypeError")

# Any other value is sent as its to_s: a Time too.
at = Time.now
made_contents.define_resource(uri: "db://time", name: "time") { |uri, ctx| at }
puts made_contents.handle_json(read_text(2, '{"uri":"db://time"}')).sub(at.to_s, "<Time#to_s>")
