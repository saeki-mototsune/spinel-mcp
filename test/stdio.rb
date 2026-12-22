require "mcp"
require "stringio"

class BoomTool < MCP::Tool
  description "Always fails"

  def self.call(args, server_context)
    raise RuntimeError, "secret"
  end
end

server = MCP::Server.new(name: "stdio_test", tools: [BoomTool])

lines = [
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}',
  "",
  '{"jsonrpc":"2.0","method":"notifications/initialized"}',
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"boom_tool","arguments":{}}}',
  '{"jsonrpc":"2.0","id":3,"method":"ping"}'
]

# No newline after the last line.
input = StringIO.new(lines.join("\n"))
output = StringIO.new(+"")
MCP::Server::Transports::StdioTransport.new(server, input: input, output: output).open
print output.string
