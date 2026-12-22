require "mcp"
require "stringio"

# A validator that fails internally fails closed: tools/call answers as for
# a tool that raises, and the server goes on answering.

captured = StringIO.new
$stderr = captured

# Stands in for a validator bug: messages for a value under "boom" raise.
module MCP
  class Tool
    module Schema
      def self.where(loc)
        raise RuntimeError, "validator bug" if loc.include?("boom")

        loc.empty? ? "root" : "`" + loc + "`"
      end
    end
  end
end

class Guarded < MCP::Tool
  input_schema(properties: { boom: { type: "integer" }, n: { type: "integer" } })

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "ran" }])
  end
end

server = MCP::Server.new(name: "v", tools: [Guarded])

def call_text(id, params)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":' + params + "}"
end

puts server.handle_json(call_text(1, '{"name":"guarded","arguments":{"boom":"x"}}'))
puts server.handle_json(call_text(2, '{"name":"guarded","arguments":{"n":"x"}}'))
puts server.handle_json(call_text(3, '{"name":"guarded","arguments":{"n":1}}'))
# Schema.errors itself still never raises.
puts JSON.generate(MCP::Tool::Schema.errors(JSON.parse('{"properties":{"boom":{"type":"integer"}}}'), JSON.parse('{"boom":"x"}')))

puts "-- defects in the server's own schema, as ruby-sdk"
# A $ref that resolves nowhere and a patternProperties name that does not
# compile fail when reached (-32603); a $ref not reached checks nothing.
defects = MCP::Server.new(name: "d")
defects.define_tool(name: "ref", input_schema: { properties: { a: { "$ref": "#/$defs/missing" }, b: { "$ref": "#/properties" } } }) do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "ran" }])
end
defects.define_tool(name: "names", input_schema: { patternProperties: { "*" => { type: "string" }, "(?<=a+)b" => { type: "string" } } }) do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "ran" }])
end
# \b in a lookbehind is checked (the ASCII rewriting of \b cannot go there).
defects.define_tool(name: "behind", input_schema: { properties: { s: { type: "string", pattern: "(?<=\\ba)b" } } }) do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "ran" }])
end
[
  '{"name":"ref","arguments":{"a":1}}',
  '{"name":"ref","arguments":{"b":1}}',
  '{"name":"ref","arguments":{"c":1}}',
  '{"name":"names","arguments":{"a":1}}',
  '{"name":"names"}',
  '{"name":"behind","arguments":{"s":"xab"}}',
  '{"name":"behind","arguments":{"s":"ab"}}'
].each_with_index do |params, i|
  puts defects.handle_json(call_text(i + 4, params))
end

# A Unicode script the engine lacks (Spinel 2026.11.29 has no \p{Hiragana},
# CRuby and later Spinel do): refused at definition with the engine's
# message, never accepted and then skipped on tools/call.
lacks = begin
  Regexp.new("\\p{Hiragana}")
  false
rescue RegexpError
  true
end
[["pattern", { properties: { s: { type: "string", pattern: "^\\p{Hiragana}+$" } } }, "character property {Hiragana} is not supported"],
 ["patternProperties", { patternProperties: { "^\\p{Hiragana}" => { type: "string" } } }, "value at `/patternProperties` does not match format: regex"]].each do |label, schema, refusal|
  scripts = MCP::Server.new(name: "s")
  ok = begin
    scripts.define_tool(name: "kana", input_schema: schema) do |args, ctx|
      MCP::Tool::Response.new([{ type: "text", text: "ran" }])
    end
    bad = label == "pattern" ? '{"s":"123 !!"}' : '{"\u3072":1}'
    wrong = scripts.handle_json(call_text(11, '{"name":"kana","arguments":' + bad + "}"))
    right = scripts.handle_json(call_text(12, '{"name":"kana","arguments":{"s":"\u3072\u3089"}}'))
    !lacks && wrong.include?("\"isError\":true") && right.include?("\"text\":\"ran\"")
  rescue ArgumentError => e
    lacks && e.message.include?(refusal)
  end
  puts "\\p{Hiragana} in " + label + ": checked, or refused where the engine lacks it: " + ok.to_s
end

$stderr = STDERR
puts "-- stderr (the reasons cut at the first colon: the engines word them apart)"
captured.string.each_line { |line| puts line.split(":").first.to_s }
