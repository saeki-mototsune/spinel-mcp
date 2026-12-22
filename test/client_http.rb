require "mcp"
require "mcp/client/http"
require "socket"

# MCP::Client::HTTP against a small HTTP server on 127.0.0.1, run in a
# thread of this program. Each exchange the client makes is answered from a
# script the test queues ahead of it (canned JSON, SSE streams, statuses),
# and every request the server reads is printed (">"): its method, path,
# headers (sorted, lower-cased, without the ones net/http itself adds) and
# body, with the request's UUID id shown as <id>. The last section drives
# the client against this package's own MCP::Server.

# The server. A script is an Array of steps, one String each, with its
# fields separated by tabs:
#   JSON <status> <extra header lines> <body>   a whole response (typed
#                                                application/json when it
#                                                has a body and no type)
#   HEAD <status> <header lines>                 the head of a stream (no
#                                                length: the body ends when
#                                                the connection closes)
#   SEND <text>                                  part of a streamed body
#   NEST                                         serve one more connection
#                                                (with the next script)
#                                                before going on
#   STALL                                        answer nothing for a while
#   HOLD                                         keep the connection open
#                                                until the test calls
#                                                `release`
#   DROP                                         close without an answer
#   MCP <extra header lines>                     MCP::Server#handle_json's
#                                                answer (202 when none)
# "<id>" in a body is the id of the request being answered.
class Stub
  attr_reader :port

  def initialize(mcp)
    @mcp = mcp
    @tcp = TCPServer.new("127.0.0.1", 0)
    @port = @tcp.addr[1]
    @scripts = Queue.new
    @log = Queue.new
    @release = Queue.new
    @thread = Thread.new { serve }
  end

  def url
    "http://127.0.0.1:" + @port.to_s + "/mcp"
  end

  def answer(steps)
    @scripts << steps
  end

  # Lets a HOLD step go on.
  def release
    @release << "go"
  end

  # Prints what the server read since the last call.
  def show
    until @log.empty?
      puts @log.pop
    end
  end

  def stop
    @scripts << ["QUIT"]
    @thread.join
    @tcp.close
  end

  private

  def serve
    loop do
      steps = @scripts.pop
      break if steps[0] == "QUIT"

      conn = @tcp.accept
      begin
        exchange(conn, steps)
      rescue StandardError
        nil # the client went away first (it stops reading once it has its answer)
      end
      begin
        conn.close
      rescue StandardError
        nil
      end
    end
  end

  def exchange(conn, steps)
    head = String.new
    while (line = conn.gets)
      break if line == "\r\n"

      head << line
    end
    lines = head.split("\r\n")
    request_line = lines.shift.to_s
    length = 0
    fields = []
    lines.each do |l|
      colon = l.index(":").to_i
      name = l[0, colon].to_s.downcase
      value = l[colon + 1, l.length].to_s.strip
      length = value.to_i if name == "content-length"
      next if ["host", "user-agent", "content-length", "connection"].include?(name)

      fields << name + ": " + value
    end
    body = length > 0 ? conn.read(length).to_s : String.new
    body = body.force_encoding("UTF-8")
    id = String.new
    if body.start_with?("{")
      parsed = MCP::J.obj(JSON.parse(body))
      id = MCP::J.str(parsed["id"])
    end
    shown = id.length == 36 ? body.sub(id, "<id>") : body
    # MCP::VERSION is the default clientInfo version.
    shown = shown.sub('"version":"' + MCP::VERSION + '"', '"version":"<MCP::VERSION>"')
    @log << "> " + request_line.split(" ")[0].to_s + " " + request_line.split(" ")[1].to_s + " " + fields.sort.join(" | ")
    @log << "  " + shown unless shown.empty?
    steps.each do |step|
      # Compared as bytes: Spinel 2026.12.22's start_with? is false when the
      # byte after the prefix continues a character ("SEND\t\x82...").
      if step.b.start_with?("SEND\t")
        # Bytes, so that a body may split a character between two parts.
        conn.write(step.b.byteslice(5, step.bytesize - 5).to_s.gsub("<id>", id))
        conn.flush
        sleep 0.05
        next
      end

      f = step.split("\t", -1)
      case f[0]
      when "JSON"
        text = f[3].to_s.gsub("<id>", id)
        extra = f[2].to_s
        extra = "Content-Type: application/json\r\n" + extra unless text.empty? || extra.downcase.include?("content-type")
        conn.write("HTTP/1.1 " + f[1].to_s + " X\r\n" + extra + "Content-Length: " + text.bytesize.to_s +
                   "\r\nConnection: close\r\n\r\n" + text)
      when "HEAD"
        conn.write("HTTP/1.1 " + f[1].to_s + " X\r\n" + f[2].to_s + "Connection: close\r\n\r\n")
      when "NEST"
        inner = @scripts.pop
        nested = @tcp.accept
        begin
          exchange(nested, inner)
        ensure
          nested.close
        end
      when "STALL"
        sleep 1.5
      when "HOLD"
        @release.pop
      when "DROP"
        nil
      when "MCP"
        answer = @mcp.handle_json(body).to_s
        if answer.empty?
          conn.write("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        else
          conn.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" + f[1].to_s + "Content-Length: " +
                     answer.bytesize.to_s + "\r\nConnection: close\r\n\r\n" + answer)
        end
      end
    end
  end
end

def json(status, body, extra = "")
  "JSON\t" + status.to_s + "\t" + extra + "\t" + body
end

def head(status, headers)
  "HEAD\t" + status.to_s + "\t" + headers
end

def sse_head
  head(200, "Content-Type: text/event-stream\r\n")
end

def send_text(text)
  "SEND\t" + text
end

ACK = "JSON\t202\t\t"
INIT_RESULT = '{"jsonrpc":"2.0","id":"<id>","result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},' \
              '"serverInfo":{"name":"stub","version":"1.0"}}}'

def show(label, value)
  puts label + ": " + JSON.generate(value)
end

# A response with its UUID id shown as <id>.
def show_response(label, response)
  return puts(label + ": null") if response.nil?

  copy = MCP::J.empty_hash
  response.each do |k, v|
    copy[k] = k == "id" && MCP::J.str(v).length == 36 ? "<id>" : v
  end
  show label, copy
end

def show_error(e)
  puts e.class.to_s + ": " + e.message
  puts "  error_type=" + e.error_type.inspect + " request=" +
       JSON.generate(e.request).sub('"version":"' + MCP::VERSION + '"', '"version":"<MCP::VERSION>"') +
       " original_error=" + e.original_error.class.to_s
end

def transport(url, headers = {}, max_message_bytes = MCP::Client::HTTP::MAX_MESSAGE_BYTES)
  MCP::Client::HTTP.new(url: url, headers: headers, max_message_bytes: max_message_bytes, read_timeout: 5)
end

stub = Stub.new(MCP::Server.new(name: "stub", version: "1.0"))
url = stub.url

puts "-- connect: initialize, then notifications/initialized with the session headers"
http = transport(url, { "Authorization" => "Bearer token-1", "X-Trace" => "t" })
client = MCP::Client.new(transport: http)
show "connected", client.connected?
stub.answer([json(200, INIT_RESULT, "Mcp-Session-Id: sess-1\r\n")])
stub.answer([ACK])
show "connect", client.connect
stub.show
show "connected", client.connected?
show "session_id", http.session_id
show "protocol_version", client.protocol_version
show "connect again", client.connect
stub.show
puts http.inspect.sub(":" + stub.port.to_s + "/", ":<port>/")

puts "-- requests carry Mcp-Method and Mcp-Name"
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{}}')])
show "ping", client.ping
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}}')])
puts client.tools.map { |t| MCP::J.str(t.name) }.join(",")
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"content":[{"type":"text","text":"こんにちは"}]}}')])
show_response "call_tool", client.call_tool(name: "echo", arguments: { message: "こんにちは" })
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"content":[]}}')])
show_response "call_tool", client.call_tool(name: "挨拶", arguments: {})
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"content":[]}}')])
show_response "call_tool", client.call_tool(name: " padded")
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"contents":[{"uri":"file:///a","text":"A"}]}}')])
show "read_resource", client.read_resource(uri: "file:///a")
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"messages":[]}}')])
show "get_prompt", client.get_prompt(name: "greet", arguments: { "who" => "x" })
stub.show

puts "-- an SSE answer: a ping and other messages before the response"
stub.answer([sse_head,
             send_text(": a comment\n\nevent: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n\n"),
             "NEST",
             send_text("data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{}}\n\n" \
                       "data: {\"jsonrpc\":\"2.0\",\"id\":\"other\",\"result\":{\"wrong\":true}}\n\n" \
                       "data: not json\n\ndata: [1]\n\ndata:\n\n"),
             send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\n"),
             send_text("data:  \"result\":{\"content\":[{\"type\":\"text\",\"text\":\"\xE3\x81"),
             send_text("\x82\"}]}}\r\n\r\n"),
             send_text("data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/late\"}\n\n")])
stub.answer([ACK])
show_response "call_tool", client.call_tool(name: "echo")
stub.show

puts "-- an SSE answer is read as it arrives: the response while the stream stays open"
stub.answer([sse_head, send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\"result\":{\"streamed\":true}}\n\n"), "HOLD"])
show "ping", client.ping
stub.release
stub.show

puts "-- an SSE answer: other server requests get -32601; CR line ends"
stub.answer([sse_head,
             send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"method\":\"sampling/createMessage\",\"params\":{}}\r\r"),
             "NEST",
             send_text("data: {\"jsonrpc\":\"2.0\",\"id\":[1],\"method\":\"ping\"}\r"),
             send_text("\n\r\n"),
             "NEST",
             send_text("data: {\"jsonrpc\":\"1.0\",\"id\":3,\"method\":\"ping\"}\n\n" \
                       "data: {\"jsonrpc\":\"2.0\",\"id\":1e400,\"method\":\"ping\"}\n\n" \
                       "data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\"result\":{}}\n\n")])
stub.answer([ACK])
stub.answer([json(200, "")])
show "ping", client.ping
stub.show

puts "-- an SSE answer: a response without an id answers; an error raises ServerError"
stub.answer([sse_head,
             send_text("data: {\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"bad id\"}}\n\n")])
begin
  client.ping
rescue MCP::Client::ServerError => e
  puts "ServerError: " + e.message + " " + e.code.inspect
end
stub.show

puts "-- an SSE stream that ends without the response"
stub.answer([sse_head, send_text("data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.show

puts "-- content types"
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{}}', "Content-Type: Application/JSON ; charset=utf-8\r\n")])
show "ping", client.ping
stub.answer([head(200, "Content-Type: TEXT/event-stream ;x=1\r\n"),
             send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\"result\":{}}\n\n")])
show "ping", client.ping
stub.answer([json(200, "<html></html>", "Content-Type: text/html\r\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([json(200, "{}", "Content-Type: application/jsonx\r\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([json(200, "")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.show

puts "-- JSON bodies"
stub.answer([json(200, '{"jsonrpc":"2.0","id":1,"result":{"other":"id"}}', "Content-Type: application/json\r\n")])
show "ping", client.ping
stub.answer([json(200, '{"jsonrpc":"1.0","id":"<id>","result":{}}', "Content-Type: application/json\r\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([json(200, "[1]", "Content-Type: application/json\r\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([json(200, "{oops", "Content-Type: application/json\r\n")])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  # The parser's own words differ between json versions.
  puts e.message.split(":")[0].to_s + ": " + e.error_type.inspect
end
stub.answer([json(200, "", "Content-Type: application/json\r\n")])
show_response "call_tool with an empty body", client.call_tool(name: "echo")
stub.answer([ACK])
show_response "call_tool with 202", client.call_tool(name: "echo")
# ruby-sdk raises NoMethodError here (a deliberate difference).
if ENV["MCP_HTTP_UPSTREAM"].nil?
  stub.answer([ACK])
  begin
    client.ping
  rescue MCP::Client::ValidationError => e
    puts "ValidationError: " + e.message
  end
end
stub.show

puts "-- HTTP statuses"
[400, 401, 403, 422, 500, 302].each do |status|
  stub.answer([json(status, '{"jsonrpc":"2.0","id":"<id>","result":{}}', "Content-Type: application/json\r\n")])
  begin
    client.ping
    puts status.to_s + ": no error"
  rescue MCP::Client::RequestHandlerError => e
    show_error e
  end
end
stub.show

puts "-- notifications"
stub.answer([ACK])
show "send_notification", http.send_notification(notification: { "jsonrpc" => "2.0", "method" => "notifications/progress" })
stub.answer([json(500, "boom", "Content-Type: text/plain\r\n")])
begin
  http.send_notification(notification: { "jsonrpc" => "2.0", "method" => "notifications/progress" })
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.show

puts "-- 404 with a session: the session expired"
stub.answer([json(404, "", "Content-Type: text/plain\r\n")])
begin
  client.ping
rescue MCP::Client::SessionExpiredError => e
  show_error e
end
show "connected", client.connected?
show "session_id", http.session_id
show "server_info", client.server_info
stub.answer([json(404, "", "Content-Type: text/plain\r\n")])
begin
  client.ping
rescue MCP::Client::SessionExpiredError => e
  puts "unexpected: " + e.message
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.show

puts "-- close: DELETE with the session"
stub.answer([json(200, INIT_RESULT, "Mcp-Session-Id: sess-2\r\n")])
stub.answer([ACK])
client.connect
stub.answer([json(200, "")])
show "close", http.close
show "connected", client.connected?
show "session_id", http.session_id
show "close without a session", http.close
stub.answer([json(200, INIT_RESULT, "Mcp-Session-Id: sess-3\r\n")])
stub.answer([ACK])
client.connect
stub.answer([json(405, "")])
show "close on 405", http.close
stub.answer([json(200, INIT_RESULT, "Mcp-Session-Id: sess-4\r\n")])
stub.answer([ACK])
client.connect
stub.answer([json(404, "")])
show "close on 404", http.close
stub.show

puts "-- a failed handshake leaves no session"
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","error":{"code":-32602,"message":"Unsupported"}}',
                  "Mcp-Session-Id: sess-5\r\n")])
begin
  client.connect
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
show "session_id", http.session_id
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"protocolVersion":"1999-01-01"}}', "Mcp-Session-Id: sess-6\r\n")])
begin
  client.connect
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
show "session_id", http.session_id
show "protocol_version", client.protocol_version
stub.answer([ACK])
begin
  client.connect
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([json(200, INIT_RESULT, "Mcp-Session-Id: sess-7\r\n")])
stub.answer([json(500, "")])
begin
  client.connect
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
show "session_id", http.session_id
show "connected", client.connected?
begin
  client.connect(protocol_version: "2026-07-28")
rescue ArgumentError => e
  puts "ArgumentError: " + e.message
end
stub.show

puts "-- a session id is kept only from the answer to initialize"
stub.answer([json(200, INIT_RESULT)])
stub.answer([ACK])
client.connect
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{}}', "Mcp-Session-Id: late\r\n")])
client.ping
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{}}')])
client.ping
show "close without a session", http.close
stub.show

puts "-- size limits"
small = transport(url, {}, 64)
stub.answer([json(200, '{"jsonrpc":"2.0","id":"<id>","result":{"text":"' + ("x" * 100) + '"}}')])
begin
  MCP::Client.new(transport: small).ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([sse_head, send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\"result\":{\"text\":\"" + ("x" * 100))])
begin
  MCP::Client.new(transport: small).ping
rescue MCP::Client::RequestHandlerError => e
  show_error e
end
stub.answer([sse_head, send_text("data: {\"jsonrpc\":\"2.0\",\"id\":\"<id>\",\"result\":{}}\n\n" + ("y" * 100))])
show "ping, the response before the excess", MCP::Client.new(transport: small).ping
stub.show

puts "-- a server that goes away"
stub.answer(["DROP"])
begin
  client.ping
rescue MCP::Client::RequestHandlerError => e
  puts e.class.to_s + ": " + e.message + " " + e.error_type.inspect
end
stub.show
if ENV["MCP_HTTP_UPSTREAM"].nil?
  stub.answer(["STALL"])
  begin
    MCP::Client.new(transport: MCP::Client::HTTP.new(url: url, read_timeout: 0.5)).ping
  rescue MCP::Client::RequestHandlerError => e
    puts e.class.to_s + ": " + e.message + " " + e.error_type.inspect
  end
  stub.show
end
gone = TCPServer.new("127.0.0.1", 0)
gone_port = gone.addr[1]
gone.close
begin
  MCP::Client.new(transport: transport("http://127.0.0.1:" + gone_port.to_s + "/mcp")).connect
rescue MCP::Client::RequestHandlerError => e
  show_error e
end

if ENV["MCP_HTTP_UPSTREAM"].nil?
  puts "-- against MCP::Server"
  server = MCP::Server.new(name: "httptest", version: "2.0")
  server.define_tool(name: "shout", description: "Upcases text",
                     input_schema: { properties: { text: { type: "string" } }, required: ["text"] }) do |args, ctx|
    MCP::Tool::Response.new([{ type: "text", text: args.str("text").upcase + "!" }])
  end
  real = Stub.new(server)
  live = MCP::Client.new(transport: transport(real.url))
  real.answer(["MCP\tMcp-Session-Id: live-1\r\n"])
  real.answer(["MCP\t"])
  show "connect", live.connect
  real.answer(["MCP\t"])
  puts live.tools.map { |t| MCP::J.str(t.name) }.join(",")
  real.answer(["MCP\t"])
  show_response "call_tool", live.call_tool(name: "shout", arguments: { text: "héllo" })
  real.answer([json(200, "")])
  live.transport.close
  real.show
  real.stop
end

stub.stop

if ENV["MCP_HTTP_UPSTREAM"].nil?
  puts "-- SSEParser, fed in explicit chunks"
  def feed_all(chunks)
    parser = MCP::Client::HTTP::SSEParser.new
    out = []
    chunks.each do |chunk|
      events = parser.feed(chunk)
      out << events.map { |e| e.length > 40 ? e.length.to_s + " bytes" : JSON.generate(e.force_encoding("UTF-8")) }.join(",")
    end
    puts out.join(" | ") + " (held " + parser.buffered_bytes.to_s + ")"
  end
  feed_all(["data: a\r", "\ndata: b\r", "\n\r", "\n"])
  feed_all(["data: a\r", "\r", "data: b\n", "\n"])
  feed_all(["data: a\r", "", "\n\n"])
  feed_all(["data: x\xE3".b, "\x81".b, "\x82y\n\n".b])
  feed_all(["data: one\ndata:two\ndata:  three\n", "\n"])
  feed_all([": comment\nevent: e\nid: 7\nretry: 10\ndata\n\n", "data:\n\n", "id: 8\n\n"])
  feed_all(["da", "ta", ": ", "par", "tial"])
  feed_all(["data: " + ("z" * 5000), "\n", "\n"])
  feed_all(["data:\tt\n\ndata:\x0Bv\n\nfoo\ndata\x3Aw\n\n"])
end
puts "done"
