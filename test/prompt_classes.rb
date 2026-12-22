require "mcp"
require "mcp/prompt"

class Greeting < MCP::Prompt
  description "Greets someone"
  arguments([MCP::Prompt::Argument.new(name: "name", title: "Name", description: "who to greet", required: true)])

  def self.template(args, server_context)
    MCP::Prompt::Result.new(
      description: "greeting",
      messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new("こんにちは、" + args.str("name")))]
    )
  end
end

class FullPrompt < MCP::Prompt
  prompt_name "full"
  title "Full"
  description "everything"
  arguments([
    MCP::Prompt::Argument.new(name: "a"),
    MCP::Prompt::Argument.new(name: "b", required: true),
    MCP::Prompt::Argument.new(name: :c, required: true)
  ])
  meta({ vendor: { level: 2 } })
end

class MyApp
  class NoArgsPrompt < MCP::Prompt
  end
end

plain = MCP::Prompt.define(name: "plain") do |args, ctx|
  MCP::Prompt::Result.new(messages: [MCP::Prompt::Message.new(role: :assistant, content: { type: "text", text: "plain " + args.str("x") })])
end

full_defined = MCP::Prompt.define(
  name: "defined", title: "T", description: "d",
  arguments: [MCP::Prompt::Argument.new(name: "q", description: "query", required: true)],
  meta: { k: "v" }
) { |args, ctx| MCP::Prompt::Result.new }

def mcp_args(text)
  MCP::Args.new(MCP::J.obj(JSON.parse(text)))
end

puts JSON.generate(Greeting.mcp_definition)
puts JSON.generate(FullPrompt.mcp_definition)
puts JSON.generate(MyApp::NoArgsPrompt.mcp_definition)
puts JSON.generate(plain.mcp_definition)
puts JSON.generate(full_defined.mcp_definition)
puts JSON.generate(Greeting.to_h)
puts JSON.generate(plain.to_h)
puts Greeting.prompt_name
puts Greeting.description

puts JSON.generate(Greeting.template(mcp_args('{"name":"太郎"}'), nil).mcp_h)
puts JSON.generate(plain.template(mcp_args('{"x":"y"}'), nil).mcp_h)
puts JSON.generate(full_defined.template(mcp_args("{}"), nil).to_h)

puts Greeting.mcp_required.join(",")
puts FullPrompt.mcp_required.join(",")
puts MyApp::NoArgsPrompt.mcp_required.size
puts plain.mcp_required.size
puts full_defined.mcp_required.join(",")

# One `define` call site run twice (what a server's define_prompt does): the two
# prompts stay separate.
def make_prompt(prompt_name, reply)
  MCP::Prompt.define(name: prompt_name) do |args, ctx|
    MCP::Prompt::Result.new(messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new(reply))])
  end
end

mixed = [Greeting, plain, make_prompt("first", "1st"), make_prompt("second", "2nd")]
mixed.each do |p|
  puts p.mcp_name
  puts JSON.generate(p.mcp_definition)
  puts p.mcp_required.size
  puts JSON.generate(p.template(mcp_args('{"name":"花子"}'), nil).mcp_h)
end
found = mixed.find { |p| p.mcp_name == "first" }
puts JSON.generate(found.template(mcp_args("{}"), nil).mcp_h) unless found.nil?

begin
  MyApp::NoArgsPrompt.template(mcp_args("{}"), nil)
rescue NotImplementedError => e
  puts e.message
end

puts JSON.generate(MCP::Prompt::Argument.new(name: "n", title: "t", description: "d").mcp_h)
puts JSON.generate(MCP::Prompt::Message.new(role: "user", content: { "type" => "text", "text" => "h" }).to_h)
puts JSON.generate(MCP::Prompt::Result.new(description: "only").mcp_h)
puts JSON.generate(MCP::Prompt::Result.new(meta: { a: 1 }).mcp_h)
puts MyApp::NoArgsPrompt.arguments.size
