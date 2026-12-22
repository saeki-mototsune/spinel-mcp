require "mcp"
require "mcp/stdio_transport"
require "stringio"

# Stands in for MCP::Server: the transport only uses handle_json.
class FakeServer
  attr_accessor :transport

  def initialize
    @transport = nil
  end

  def handle_json(line, session = nil)
    return "" if line.include?("notifications/")

    transport = @transport
    transport.close if transport && line.include?("close-now")
    "answer:" + line
  end
end

class CountingOutput < StringIO
  attr_reader :flushes

  def initialize
    super(+"")
    @flushes = 0
  end

  def flush
    @flushes += 1
    super
  end
end

def serve(text)
  server = FakeServer.new
  output = CountingOutput.new
  transport = MCP::Server::Transports::StdioTransport.new(server, input: StringIO.new(text), output: output)
  server.transport = transport
  p transport.open
  print output.string
  p output.flushes
end

puts "-- blank lines (answered too), notification, no final newline"
serve("first\n\n   \nnotifications/initialized\n  padded  \r\n日本語\nlast")

puts "-- close stops after the current line"
serve("one\nclose-now\nnever\n")

puts "-- empty input"
serve("")

# The bad frame reaches the server, which answers it; the loop goes on.
puts "-- invalid UTF-8 does not end the loop"
server = FakeServer.new
output = StringIO.new(+"")
MCP::Server::Transports::StdioTransport.new(server, input: StringIO.new("\xff\nafter\n"), output: output).open
p output.string.bytes
