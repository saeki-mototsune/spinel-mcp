require "mcp"

# tools/call checks the arguments against the tool's input schema after the
# missing-required check, as ruby-sdk (Configuration#validate_tool_call_arguments).
# Every answer is ruby-sdk 1.14.0's for the same tools and requests.

class Check < MCP::Tool
  input_schema(properties: { a: { type: "integer", minimum: 1 }, b: { type: "string", enum: ["x", "y"] } }, required: ["a"])

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "ran " + JSON.generate(args.to_h) }])
  end
end

class Plain < MCP::Tool
  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "ran " + JSON.generate(args.to_h) }])
  end
end

def build(validate)
  server = MCP::Server.new(name: "v", tools: [Check, Plain], validate_tool_call_arguments: validate)
  # Another dialect named in $schema: still checked as 2020-12, as ruby-sdk.
  server.define_tool(name: "draft7", input_schema: { "$schema": "http://json-schema.org/draft-07/schema#", properties: { n: { "$ref": "#/$defs/pos" } }, "$defs": { pos: { type: "number", exclusiveMinimum: 0 } } }) do |args, ctx|
    MCP::Tool::Response.new([{ type: "text", text: "ran " + JSON.generate(args.to_h) }])
  end
  # Absent arguments are checked as {}.
  server.define_tool(name: "nonempty", input_schema: { minProperties: 1 }) do |args, ctx|
    MCP::Tool::Response.new([{ type: "text", text: "ran " + JSON.generate(args.to_h) }])
  end
  server
end

def call_text(id, params)
  '{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":' + params + "}"
end

on = build(true)
off = build(false)
default = MCP::Server.new(name: "d", tools: [Check])

[
  '{"name":"check","arguments":{"a":1,"b":"x"}}',
  '{"name":"check","arguments":{"a":"1"}}',
  '{"name":"check","arguments":{"a":0}}',
  '{"name":"check","arguments":{"a":1,"b":"z"}}',
  '{"name":"check","arguments":{"a":1.5,"b":2}}',
  '{"name":"check","arguments":{"b":"z"}}',
  '{"name":"check","arguments":{"a":2,"extra":[1]}}',
  '{"name":"check","arguments":{"a":1.0}}',
  '{"name":"plain","arguments":{"anything":true}}',
  '{"name":"plain"}',
  '{"name":"draft7","arguments":{"n":3}}',
  '{"name":"draft7","arguments":{"n":0}}',
  '{"name":"draft7","arguments":{"n":"3"}}',
  '{"name":"nonempty"}',
  '{"name":"nonempty","arguments":{"k":1}}'
].each_with_index do |params, i|
  puts on.handle_json(call_text(i + 1, params))
end

puts "-- validate_tool_call_arguments: false"
[
  '{"name":"check","arguments":{"a":"1","b":"z"}}',
  '{"name":"check","arguments":{"b":"z"}}',
  '{"name":"nonempty"}'
].each_with_index do |params, i|
  puts off.handle_json(call_text(i + 16, params))
end

puts "-- default"
puts default.handle_json(call_text(19, '{"name":"check","arguments":{"a":0}}'))

puts "-- not a boolean"
begin
  MCP::Server.new(name: "x", validate_tool_call_arguments: "yes")
  puts "accepted"
rescue ArgumentError => e
  puts e.class.name + ": " + e.message
end
begin
  MCP::Server.new(name: "x", validate_tool_call_arguments: nil)
  puts "accepted"
rescue ArgumentError => e
  puts e.class.name + ": " + e.message
end
