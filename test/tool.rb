require "mcp"

class EchoTool < MCP::Tool
  description "Echoes the message"
  input_schema(properties: { message: { type: "string" } }, required: ["message"])
  annotations(read_only_hint: true)

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
  end
end

class Named < MCP::Tool
  tool_name "custom.name-1"
end

class FullTool < MCP::Tool
  title "Full"
  description "everything"
  input_schema(properties: { "kind" => { type: :string, enum: [:a, "b"] } })
  output_schema(properties: { n: { type: "integer" } }, required: [:n])
  annotations(title: "F", read_only_hint: false, destructive_hint: false, idempotent_hint: true, open_world_hint: false)
  meta({ vendor: { level: 2 } })
end

adder = MCP::Tool.define(name: "add", description: "adds") do |args, ctx|
  MCP::Tool::Response.new([MCP::Content::Text.new((args.int("a") + args.int("b")).to_s)])
end

defined = MCP::Tool.define(
  name: "defined", title: "T", description: "d",
  input_schema: { properties: { q: { type: "string" } }, required: ["q"] },
  output_schema: { properties: { r: { type: "string" } } },
  annotations: { idempotent_hint: true },
  meta: { k: "v" }
) { |args, ctx| MCP::Tool::Response.new([]) }

def mcp_args(text)
  MCP::Args.new(MCP::J.obj(JSON.parse(text)))
end

puts JSON.generate(EchoTool.to_h)
puts Named.mcp_name
puts JSON.generate(adder.mcp_definition)
puts JSON.generate(FullTool.mcp_definition)
puts JSON.generate(defined.mcp_definition)
puts EchoTool.mcp_required.join(",")
puts Named.mcp_required.size
puts FullTool.tool_name
puts EchoTool.description

echoed = EchoTool.call(mcp_args('{"message":"こんにちは"}'), nil)
puts JSON.generate(echoed.mcp_result)
puts echoed.error?
puts JSON.generate(adder.call(mcp_args('{"a":2,"b":3}'), nil).to_h)

%w[HTTPGetTool MyApp::EchoTool Echo A::B::get-ABCThing2Go].each do |n|
  puts MCP::StringUtils.handle_from_class_name(n)
end

["bad name", "a" * 129, ""].each do |bad|
  begin
    MCP::Tool.define(name: bad)
    puts "accepted"
  rescue ArgumentError => e
    puts e.message
  end
end
puts MCP::Tool.define(name: "a" * 128).mcp_name.length

begin
  Named.call(mcp_args("{}"), nil)
rescue NotImplementedError => e
  puts e.message
end

puts JSON.generate(MCP::Tool::Response.new([], error: true).mcp_result)
puts JSON.generate(MCP::Tool::Response.new.mcp_result)
puts JSON.generate(MCP::Tool::Response.new([{ "type" => "text", "text" => "s" }], structured_content: { "n" => 1 }).mcp_result)
puts JSON.generate(MCP::Content::Text.new("t").to_h)

tools = [EchoTool, Named, adder]
tools.each { |t| puts t.mcp_name }
[EchoTool, adder].each do |t|
  puts JSON.generate(t.call(mcp_args('{"message":"m","a":1,"b":1}'), nil).mcp_result)
end

# One `define` call site run twice (what a server's define_tool does): the two
# tools stay separate.
def make_tool(tool_name, reply)
  MCP::Tool.define(name: tool_name) { |args, ctx| MCP::Tool::Response.new([MCP::Content::Text.new(reply)]) }
end

mixed = [make_tool("first", "1st"), EchoTool, make_tool("second", "2nd")]
mixed.each do |t|
  puts t.mcp_name
  puts JSON.generate(t.mcp_definition)
  puts JSON.generate(t.call(mcp_args('{"message":"x"}'), nil).mcp_result)
  puts t.mcp_required.size
end
found = mixed.find { |t| t.mcp_name == "first" }
puts JSON.generate(found.call(mcp_args("{}"), nil).mcp_result) unless found.nil?

puts JSON.generate(MCP::Tool::Annotations.new.mcp_h)
puts JSON.generate(MCP::Tool::Annotations.new(title: "A", destructive_hint: false, idempotent_hint: true, open_world_hint: false, read_only_hint: true).to_h)
puts JSON.generate(MCP::Tool::Response.new([{ type: "text", text: "own order" }, MCP::Content::Text.new("t")]).mcp_result)

# String-keyed schemas and annotations, as JSON-minded callers write them;
# extra top-level schema keys are kept in the order given.
string_keyed = MCP::Tool.define(
  name: "string_keyed",
  input_schema: { "properties" => { "q" => { "type" => "string" } }, "required" => ["q"], "additionalProperties" => false },
  output_schema: { "properties" => { "r" => { "type" => "string" } }, "required" => ["r"] },
  annotations: { "read_only_hint" => true, "title" => "S" }
) { |args, ctx| MCP::Tool::Response.new([]) }
puts JSON.generate(string_keyed.mcp_definition)
puts string_keyed.mcp_required.join(",")

symbol_extra = MCP::Tool.define(
  name: "symbol_extra",
  input_schema: { type: "object", properties: { n: { type: "integer" } }, additionalProperties: false, required: [:n] },
  output_schema: { type: "array", items: { type: "string" } }
) { |args, ctx| MCP::Tool::Response.new([]) }
puts JSON.generate(symbol_extra.mcp_definition)
puts symbol_extra.mcp_required.join(",")
