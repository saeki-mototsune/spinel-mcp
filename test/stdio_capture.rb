require "mcp"
require "stringio"

# A program that puts a StringIO in $stdout (a common way to capture output)
# and also serves the stdio transport: it must build under Spinel, whose
# release 2026.11.29 refused set_encoding on $stdout once it held a StringIO.
buffer = StringIO.new(+"")
$stdout = buffer
puts "captured"
$stdout = STDOUT
print buffer.string

server = MCP::Server.new(name: "capture")
output = StringIO.new(+"")
input = StringIO.new("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
MCP::Server::Transports::StdioTransport.new(server, input: input, output: output).open
print output.string

# The transport made while $stdout is a StringIO writes there, as ruby-sdk's
# (which writes to $stdout), and leaves its encoding alone.
captured = StringIO.new(+"")
$stdout = captured
MCP::Server::Transports::StdioTransport.new(server, input: StringIO.new("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n")).open
$stdout = STDOUT
print captured.string
