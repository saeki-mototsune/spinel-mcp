require "mcp"
require "mcp/client/http"
require "socket"

# One program, one helper, MCP::Client over both transports: over Stdio to a
# child `ruby` running this package's MCP::Server, and over HTTP to the same
# server answered from a thread of this program. Run from the package root
# (as `spin test` does).

SERVER = <<~'RUBY'
  require "mcp"

  server = MCP::Server.new(name: "both-stdio", version: "1.0")
  server.define_tool(name: "echo", input_schema: { properties: { message: { type: "string" } } }) do |args, ctx|
    MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
  end
  MCP::Server::Transports::StdioTransport.new(server).open
RUBY

# Answers `count` HTTP requests, one per connection, with MCP::Server#handle_json.
class HTTPServer
  attr_reader :url

  def initialize(server, count)
    @server = server
    @tcp = TCPServer.new("127.0.0.1", 0)
    @url = "http://127.0.0.1:" + @tcp.addr[1].to_s + "/mcp"
    @thread = Thread.new { count.times { serve(@tcp.accept) } }
  end

  def stop
    @thread.join
    @tcp.close
  end

  private

  def serve(conn)
    length = 0
    while (line = conn.gets)
      break if line == "\r\n"

      length = line.split(":", 2)[1].to_s.strip.to_i if line.downcase.start_with?("content-length:")
    end
    body = length > 0 ? conn.read(length).to_s.force_encoding("UTF-8") : String.new
    answer = @server.handle_json(body).to_s
    if answer.empty?
      conn.write("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    else
      conn.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + answer.bytesize.to_s +
                 "\r\nConnection: close\r\n\r\n" + answer)
    end
    conn.close
  end
end

def drive(label, client)
  info = client.connect
  puts label + ": " + JSON.generate(info["serverInfo"]) + " connected=" + client.connected?.to_s
  puts "  tools=" + client.tools.map { |t| t.name }.join(",")
  result = MCP::J.obj(client.call_tool(name: "echo", arguments: { message: "hé " + label })["result"])
  puts "  " + MCP::J.str(MCP::J.obj(MCP::J.array(result["content"])[0])["text"])
  client.ping
  puts "  ping ok"
end

stdio = MCP::Client.new(transport: MCP::Client::Stdio.new(command: "ruby", args: ["-EUTF-8", "-I", Dir.pwd, "-e", SERVER],
                                                          read_timeout: 30))
http_server = MCP::Server.new(name: "both-http", version: "1.0")
http_server.define_tool(name: "echo", input_schema: { properties: { message: { type: "string" } } }) do |args, ctx|
  MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
end
# initialize, notifications/initialized, tools/list, tools/call, ping
served = HTTPServer.new(http_server, 5)
http = MCP::Client.new(transport: MCP::Client::HTTP.new(url: served.url, read_timeout: 5))

[["stdio", stdio], ["http", http]].each { |label, client| drive(label, client) }
stdio.transport.close
http.transport.close
served.stop
puts "done"
