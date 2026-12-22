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

# As ruby-sdk: a line that reaches the limit before its newline is not
# answered and ends the connection, so what follows is never served.
def serve_limited(text)
  output = StringIO.new(+"")
  transport = MCP::Server::Transports::StdioTransport.new(FakeServer.new, input: StringIO.new(text), output: output, max_line_bytes: 16)
  p transport.open
  print output.string
end

puts "-- a 40-byte line ends the connection"
serve_limited("before\n" + "x" * 40 + "\nshort\n")

puts "-- the newline counts toward the limit: 15 bytes and a newline fit"
serve_limited("x" * 15 + "\nshort\n")

puts "-- 16 bytes and a newline do not"
serve_limited("x" * 16 + "\nshort\n")

puts "-- a final line without a newline: 15 bytes are served, 16 are not"
serve_limited("y" * 15)
serve_limited("y" * 16)

puts "-- the limit is in bytes, not characters"
serve_limited("日日日日日\nok\n")
serve_limited("日日日日日日\nok\n")

puts "-- invalid max_line_bytes"
[0, -1].each do |limit|
  begin
    MCP::Server::Transports::StdioTransport.new(FakeServer.new, max_line_bytes: limit)
    puts "accepted"
  rescue ArgumentError => e
    puts e.message
  end
end

# Ctrl-C while waiting for a line.
class InterruptedInput
  def gets(separator, limit)
    raise Interrupt
  end
end

puts "-- Interrupt ends open quietly"
output = StringIO.new(+"")
p MCP::Server::Transports::StdioTransport.new(FakeServer.new, input: InterruptedInput.new, output: output).open
p output.string
