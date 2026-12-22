require "mcp"
require "stringio"

class Greeting < MCP::Prompt
  description "Greets someone"
  arguments([MCP::Prompt::Argument.new(name: "name", description: "who to greet", required: true)])

  def self.template(args, server_context)
    MCP::Prompt::Result.new(
      description: "greeting",
      messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new("こんにちは、" + args.str("name")))]
    )
  end
end

class Broken < MCP::Prompt
  def self.template(args, server_context)
    raise RuntimeError, "secret"
  end
end

class Unwritten < MCP::Prompt
end

captured = StringIO.new
$stderr = captured

server = MCP::Server.new(name: "prompts", prompts: [Greeting, Broken, Unwritten], server_context: { "who" => "サーバ" })
made = server.define_prompt(name: "plain", description: "no arguments") do |args, ctx|
  MCP::Prompt::Result.new(messages: [
    MCP::Prompt::Message.new(role: "assistant", content: { type: "text", text: "plain " + MCP::J.str(MCP::J.obj(ctx)["who"]) })
  ])
end
puts made.mcp_name
server.define_prompt(name: "fails") { |args, ctx| raise ArgumentError, "inner" }
puts server.prompts.keys.join(",")

def get_text(id, params)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"prompts/get","params":' + params + "}"
end

[
  '{"jsonrpc":"2.0","id":1,"method":"prompts/list"}',
  get_text(2, '{"name":"greeting","arguments":{"name":"太郎"}}'),
  get_text(3, '{"name":"greeting"}'),
  get_text(4, '{"name":"greeting","arguments":{}}'),
  get_text(5, '{"name":"nope","arguments":{}}'),
  get_text(6, '{"arguments":{}}'),
  get_text(7, '{"name":"greeting","arguments":"x"}'),
  get_text(8, '{"name":"greeting","arguments":[]}'),
  get_text(9, '{"name":"greeting","arguments":null}'),
  get_text(10, "[]"),
  '{"jsonrpc":"2.0","id":11,"method":"prompts/get"}',
  get_text(12, '{"name":"plain"}'),
  get_text(13, '{"name":"broken"}'),
  get_text(14, '{"name":"unwritten"}'),
  get_text(15, '{"name":"fails"}'),
  '{"jsonrpc":"2.0","id":16,"method":"ping"}',
  get_text(17, '{"name":5}'),
  get_text('"s-1"', '{"name":"greeting","arguments":{"name":"id"}}'),
  '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"broken"}}',
  # Not valid UTF-8: the error text quoting it is scrubbed, as ruby-sdk.
  get_text(18, "{\"name\":\"\xFF\"}"),
  get_text(19, "{\"name\":\"greeting\",\"arguments\":{\"name\":\"\xC3\"}}")
].each do |text|
  puts server.handle_json(text)
end

puts "stderr:"
print captured.string

begin
  server.define_prompt(description: "no name") { |args, ctx| MCP::Prompt::Result.new }
  puts "accepted"
rescue ArgumentError => e
  puts e.message
end

begin
  MCP::Server.new(name: "n", prompts: [MCP::Prompt.define(description: "no name")])
  puts "accepted"
rescue ArgumentError => e
  puts e.message
end

plain = MCP::Server.new(name: "p")
puts plain.handle_json('{"jsonrpc":"2.0","id":1,"method":"prompts/list"}')
puts plain.handle_json(get_text(2, '{"name":"greeting"}'))

narrow = MCP::Server.new(name: "narrow", prompts: [Greeting], capabilities: { "tools" => {} })
puts narrow.handle_json('{"jsonrpc":"2.0","id":1,"method":"prompts/list"}')
puts narrow.handle_json(get_text(2, '{"name":"greeting"}'))
