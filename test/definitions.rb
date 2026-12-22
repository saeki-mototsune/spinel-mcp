require "mcp"

def show_error
  yield
  puts "accepted"
rescue ArgumentError => e
  puts "ArgumentError: " + e.message
end

puts "-- annotations: unknown keys refused, an Annotations taken as it is, nil left out"
show_error { MCP::Tool.define(name: "a", annotations: { readOnlyHint: true, destructiveHint: false }) }
show_error { MCP::Tool.define(name: "a", annotations: { "read_only" => true }) }
show_error { MCP::Tool.define(name: "a", annotations: "x") }
notes = MCP::Tool::Annotations.new(read_only_hint: true, destructive_hint: false)
from_object = MCP::Tool.define(name: "obj", annotations: notes)
puts JSON.generate(from_object.mcp_definition)
puts from_object.annotations.equal?(notes)
puts JSON.generate(MCP::Tool.define(name: "nils", annotations: { destructive_hint: nil, title: nil }).mcp_definition)
puts JSON.generate(MCP::Tool.define(name: "strs", annotations: { "read_only_hint" => true, "title" => "T" }).mcp_definition)

class ObjectNotes < MCP::Tool
  annotations(MCP::Tool::Annotations.new(idempotent_hint: true))
end
puts JSON.generate(ObjectNotes.mcp_definition)
class NilNotes < MCP::Tool
  annotations(read_only_hint: nil, title: "N")
end
puts JSON.generate(NilNotes.mcp_definition)
# The class DSL refuses the same keys. Called on a named class rather than
# raised from a Class.new block: Spinel 2026.11.23.7035 does not hand an
# exception raised in a Class.new block to the rescue around it.
class RefusedNotes < MCP::Tool
end
show_error { RefusedNotes.annotations(readOnlyHint: true) }

puts "-- class-DSL schemas take what ruby-sdk takes"
class ArrayOut < MCP::Tool
  input_schema(properties: { a: { type: "string" } }, additionalProperties: false)
  output_schema(type: "array", items: { type: "integer" })
end
puts JSON.generate(ArrayOut.mcp_definition)
class HashSchema < MCP::Tool
  input_schema({ "properties" => { "q" => { "type" => "string" } }, "required" => ["q"] })
  output_schema({ oneOf: [{ type: "string" }, { type: "integer" }] })
end
puts JSON.generate(HashSchema.mcp_definition)
puts HashSchema.mcp_required.join(",")
class RequiredFirst < MCP::Tool
  input_schema(required: ["b"], properties: { b: { type: "integer" } })
end
puts JSON.generate(RequiredFirst.input_schema)
same = MCP::Tool.define(name: "required_first", input_schema: { required: ["b"], properties: { b: { type: "integer" } } })
puts JSON.generate(same.input_schema)

puts "-- invalid schemas are refused, as ruby-sdk"
[
  { properties: { a: { type: "strin" } }, required: "a" },
  { required: "a", type: "bad", properties: { a: { type: "x" } }, items: { type: "y" } },
  { required: [1, "a", "a"] },
  { properties: [] },
  { properties: { a: 5 } },
  { items: 5 },
  { type: ["string", "x"] },
  { type: [] },
  { type: ["string", "string"] },
  { type: 5 },
  { properties: { "a/b~" => { type: "nope" } } },
  { properties: { a: true, b: { type: ["string", "null"] } }, required: [] }
].each do |schema|
  show_error { MCP::Tool.define(name: "s", input_schema: schema) }
end
show_error { MCP::Tool.define(name: "s", output_schema: { type: "bad" }) }
class RefusedSchema < MCP::Tool
end
show_error { RefusedSchema.input_schema(properties: { a: { type: "strin" } }) }

puts "-- return in a define block, written in a method that has returned"
def build_server
  server = MCP::Server.new(name: "early")
  server.define_tool(name: "guard") do |args, ctx|
    return MCP::Tool::Response.new([{ type: "text", text: "empty" }]) if args.str("q").empty?

    MCP::Tool::Response.new([{ type: "text", text: "q=" + args.str("q") }])
  end
  server.define_prompt(name: "guard") do |args, ctx|
    return MCP::Prompt::Result.new(description: "early") if args.str("q").empty?

    MCP::Prompt::Result.new(description: "late")
  end
  server.define_resource(uri: "file:///guard", name: "guard") do |uri, ctx|
    return "early" if uri.end_with?("guard")

    "late"
  end
  server
end
early = build_server
puts early.handle_json('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"guard","arguments":{}}}')
puts early.handle_json('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"guard","arguments":{"q":"x"}}}')
puts early.handle_json('{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"guard"}}')
puts early.handle_json('{"jsonrpc":"2.0","id":4,"method":"prompts/get","params":{"name":"guard","arguments":{"q":"x"}}}')
puts early.handle_json('{"jsonrpc":"2.0","id":5,"method":"resources/read","params":{"uri":"file:///guard"}}')

puts "-- next works anywhere"
top = MCP::Server.new(name: "top")
top.define_tool(name: "guard") do |args, ctx|
  next MCP::Tool::Response.new([{ type: "text", text: "empty" }]) if args.str("q").empty?

  MCP::Tool::Response.new([{ type: "text", text: "q=" + args.str("q") }])
end
puts top.handle_json('{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"guard","arguments":{}}}')
puts top.handle_json('{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"guard","arguments":{"q":"y"}}}')

puts "-- Defined: a copy from to_h, and the readers of the class form"
tool = top.define_tool(name: "reader", title: "R", description: "reads",
                       input_schema: { properties: { q: { type: "string" } } },
                       output_schema: { properties: { r: { type: "string" } } },
                       annotations: { read_only_hint: true }, meta: { k: "v" }) { |args, ctx| MCP::Tool::Response.new }
copy = tool.to_h
copy["name"] = "renamed"
copy.delete("inputSchema")
tool.mcp_definition["description"] = "changed"
puts top.handle_json('{"jsonrpc":"2.0","id":8,"method":"tools/list"}')
puts tool.tool_name
puts tool.title
puts tool.description
puts JSON.generate(tool.input_schema)
puts JSON.generate(tool.output_schema)
puts JSON.generate(tool.annotations.to_h)
puts JSON.generate(tool.meta)
bare = MCP::Tool.define(name: "bare")
puts bare.output_schema.nil?
puts bare.annotations.nil?
puts bare.title.nil?
puts bare.meta.nil?

prompt = MCP::Prompt.define(name: "p", title: "P", description: "pd",
                            arguments: [MCP::Prompt::Argument.new(name: "who", required: true)], meta: { m: 1 })
prompt_copy = prompt.to_h
prompt_copy["name"] = "x"
puts JSON.generate(prompt.mcp_definition)
puts prompt.prompt_name
puts prompt.title
puts prompt.description
puts prompt.arguments.map { |a| a.name }.join(",")
puts JSON.generate(prompt.meta)
puts MCP::Prompt.define(name: "q").arguments.size

puts "-- registration refuses nameless prompts and resources without uri or name"
anonymous = Class.new(MCP::Prompt)
show_error { MCP::Server.new(name: "n", prompts: [anonymous]) }
named = Class.new(MCP::Prompt)
named.prompt_name("given")
puts MCP::Server.new(name: "n", prompts: [named]).prompts.keys.join(",")
show_error { MCP::Server.new(name: "n", resources: [MCP::Resource.new(uri: "db://a", name: nil)]) }
show_error { MCP::Server.new(name: "n", resources: [MCP::Resource.new(uri: nil, name: "n")]) }
show_error { MCP::Server.new(name: "n", resources: [MCP::Resource.new(uri: nil, name: nil)]) }
show_error { MCP::Server.new(name: "n").define_resource(uri: "db://b", name: nil) { |uri, ctx| "" } }
puts MCP::Server.new(name: "n", resources: [MCP::Resource.new(uri: "", name: "")]).resources.size

puts "-- Args take Symbol keys; the Strings J makes may be changed"
args = MCP::Args.new(MCP::J.obj(JSON.parse('{"who":"ann","n":2,"f":1.5,"b":true,"o":{"k":1},"a":[1]}')))
puts args.str(:who) + " " + args.int(:n).to_s + " " + args.float(:f).to_s + " " + args.bool(:b).to_s
puts JSON.generate(args.obj(:o)) + " " + JSON.generate(args.array(:a)) + " " + args.key?(:who).to_s + " " + args[:n].to_s
missing = args.str("missing")
missing << " (guest)"
puts missing
flag = MCP::J.str(true)
flag << "!"
puts flag
nothing = MCP::J.str(nil)
nothing << "filled"
puts nothing
puts MCP::J.str(nil).empty?

class SymbolTool < MCP::Tool
  input_schema(properties: { who: { type: "string" } }, required: [:who])

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "hello " + args.str(:who) + " key?=" + args.key?(:who).to_s }])
  end
end
symbols = MCP::Server.new(name: "sym", tools: [SymbolTool])
puts symbols.handle_json('{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"symbol_tool","arguments":{"who":"ann"}}}')
puts symbols.handle_json('{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"symbol_tool","arguments":{}}}')
