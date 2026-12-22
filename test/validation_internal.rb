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

$stderr = STDERR
puts "-- stderr"
print captured.string
