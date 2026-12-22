require "mcp"
require "stringio"

# MCP::Client against this package's own MCP::Server, through an in-process
# transport that hands each message to Server#handle_json. The transport
# prints every message the client sends (">"), every message it writes back
# on its own ("<"), and can put frames ahead of the server's answer or
# replace an answer, as a misbehaving server would.

captured = StringIO.new
$stderr = captured

class EchoTool < MCP::Tool
  description "Echoes the message"
  input_schema(properties: { message: { type: "string" } }, required: ["message"])
  output_schema(properties: { echoed: { type: "string" } })
  annotations(read_only_hint: true)

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }],
                            structured_content: { echoed: args.str("message") })
  end
end

class Boom < MCP::Tool
  title "Boom!"
  description "Always fails"

  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "失敗しました" }], error: true)
  end
end

class Raiser < MCP::Tool
  def self.call(args, ctx)
    raise RuntimeError, "secret"
  end
end

class Plain < MCP::Tool
  def self.call(args, ctx)
    MCP::Tool::Response.new([{ type: "text", text: "plain" }])
  end
end

class Greeting < MCP::Prompt
  description "Greets someone"
  arguments([MCP::Prompt::Argument.new(name: "name", description: "who to greet", required: true)])

  def self.template(args, server_context)
    MCP::Prompt::Result.new(
      description: "greeting",
      messages: [MCP::Prompt::Message.new(role: "user", content: MCP::Content::Text.new("こんにちは、" + args.str("name")))]
    )
  end
end

class Transport
  attr_reader :server_info
  # Frames the "server" writes ahead of its answer to the next request.
  attr_accessor :ahead
  # Replaces the server's answer to the next request (nil: keep it).
  attr_accessor :answer
  # How the `paged_method` list pages: "" (one page), "two", "same" (the
  # same nextCursor every time) or "endless" (a fresh one every time).
  attr_reader :paging
  attr_accessor :paged_method

  def paging=(mode)
    @paging = mode
    @page = 0
    @no_body = false
  end

  def initialize(server)
    @server = server
    @server_info = nil
    @connected = false
    @ahead = []
    @answer = nil
    @paging = ""
    @paged_method = "tools/list"
    @page = 0
    @no_body = false
  end

  def connected?
    @connected
  end

  def protocol_version
    info = @server_info
    case info
    when Hash then info["protocolVersion"]
    end
  end

  def connect(client_info: nil, protocol_version: nil, capabilities: {})
    return @server_info if @connected

    request = MCP::Client::Wire.initialize_request(client_info, protocol_version, capabilities)
    result = MCP::Client::Wire.initialize_result(exchange(request))
    send_notification(notification: MCP::Client::Wire.initialized_notification)
    @server_info = result
    @connected = true
    result
  end

  # Answers the next request with no response object, as an HTTP 202 or an
  # empty body does (the transport then returns nil, as ruby-sdk's HTTP).
  attr_accessor :no_body

  def send_request(request:)
    response = exchange(request)
    return response unless @no_body

    @no_body = false
    nil
  end

  def send_notification(notification:)
    text = JSON.generate(notification)
    puts "> " + text
    @server.handle_json(text)
    nil
  end

  def close
    @connected = false
    @server_info = nil
    nil
  end

  def exchange(request)
    text = JSON.generate(request)
    id = MCP::J.str(request["id"])
    # MCP::VERSION is the default clientInfo version.
    shown = text.sub(id, "<id>").sub('"version":"' + MCP::VERSION + '"', '"version":"<MCP::VERSION>"')
    puts "> " + shown + (uuid?(id) ? "" : " (id is not a UUID)")
    frames = @ahead
    @ahead = []
    answer = @answer
    @answer = nil
    frames << (answer.nil? ? paged(MCP::J.str(request["method"]), @server.handle_json(text).to_s) : answer.sub("<id>", id))
    frames.each do |frame|
      parsed = JSON.parse(frame.sub("<id>", id))
      if MCP::Client::Wire.server_request?(parsed)
        if MCP::Client::Wire.answerable_ping?(parsed)
          puts "< " + JSON.generate(MCP::Client::Wire.pong(parsed))
        end
        next
      end
      return MCP::J.obj(parsed) if MCP::Client::Wire.answers?(parsed, request)
    end
    raise MCP::Client::RequestHandlerError.new(
      "Server process closed stdout unexpectedly",
      MCP::Client::Wire.request_info(request["method"], request["params"])
    )
  end

  def uuid?(id)
    return false unless id.length == 36

    i = 0
    while i < 36
      c = id[i]
      if i == 8 || i == 13 || i == 18 || i == 23
        return false unless c == "-"
      else
        return false unless "0123456789abcdef".include?(c)
      end
      i += 1
    end
    true
  end

  def paged(method, text)
    return text unless method == @paged_method && @paging != ""

    key = { "tools/list" => "tools", "prompts/list" => "prompts", "resources/list" => "resources",
            "resources/templates/list" => "resourceTemplates" }[method].to_s
    response = MCP::J.obj(JSON.parse(text))
    result = MCP::J.obj(response["result"])
    items = MCP::J.array(result[key])
    @page += 1
    case @paging
    when "two"
      if @page == 1
        result[key] = items.first(1)
        result["nextCursor"] = "page-2"
      else
        result[key] = items.drop(1)
        @page = 0
      end
    when "same"
      result[key] = items.first(1)
      result["nextCursor"] = "again"
    else
      result[key] = items.first(1)
      result["nextCursor"] = "page-" + @page.to_s
    end
    JSON.generate(response)
  end
end

def show(label, value)
  puts label + ": " + JSON.generate(value)
end

# A response with its id checked against the request's (the transport
# printed it as <id>) and left out.
def show_response(label, response)
  id = MCP::J.str(response["id"])
  copy = MCP::J.empty_hash
  response.each { |k, v| copy[k] = k == "id" ? (id.length == 36 ? "<id>" : v) : v }
  show label, copy
end

def tool_line(tool)
  JSON.generate([tool.name, tool.title, tool.description, tool.input_schema, tool.output_schema, tool.annotations, tool.meta])
end

server = MCP::Server.new(name: "clienttest", version: "9.9", instructions: "使い方: ask",
                         tools: [EchoTool, Boom, Plain, Raiser], prompts: [Greeting])
server.define_resource(uri: "file:///readme", name: "readme", title: "説明書", mime_type: "text/markdown") do |uri, ctx|
  "# 読んでね " + uri
end
transport = Transport.new(server)
client = MCP::Client.new(transport: transport)

puts "-- before connect"
puts client.connected?
show "server_info", client.server_info
show "protocol_version", client.protocol_version

puts "-- connect"
show "connect", client.connect
puts client.connected?
show "server_info", client.server_info
show "protocol_version", client.protocol_version
show "server_capabilities", client.server_capabilities
show "instructions", client.instructions
show "connect again", client.connect

puts "-- ping"
show "ping", client.ping

puts "-- tools"
client.tools.each { |t| puts tool_line(t) }
page = client.list_tools
puts page.tools.length
show "next_cursor", page.next_cursor
show "meta", page.meta

puts "-- tools in two pages"
transport.paging = "two"
page = client.list_tools
puts page.tools.map { |t| MCP::J.str(t.name) }.join(",")
show "next_cursor", page.next_cursor
page = client.list_tools(cursor: "page-2")
puts page.tools.map { |t| MCP::J.str(t.name) }.join(",")
show "next_cursor", page.next_cursor
puts client.tools.map { |t| MCP::J.str(t.name) }.join(",")

puts "-- a server that repeats its cursor"
transport.paging = "same"
puts client.tools.map { |t| MCP::J.str(t.name) }.join(",")

puts "-- a server with endless cursors"
transport.paging = "endless"
limited = MCP::Client.new(transport: transport, max_pages: 3)
begin
  limited.tools
  puts "returned"
rescue MCP::Client::PaginationLimitError => e
  puts "PaginationLimitError: " + e.message
end
transport.paging = ""

puts "-- prompts, resources and resource templates in pages"
# "same": the second page repeats the first one's cursor, so both pages are
# read and the loop stops there; "endless" runs into max_pages.
["prompts/list", "resources/list", "resources/templates/list"].each do |method|
  transport.paged_method = method
  transport.paging = "same"
  items = case method
          when "prompts/list" then client.prompts
          when "resources/list" then client.resources
          else client.resource_templates
          end
  puts method + ": " + items.length.to_s + " items"
  transport.paging = "endless"
  begin
    case method
    when "prompts/list" then limited.prompts
    when "resources/list" then limited.resources
    else limited.resource_templates
    end
    puts "returned"
  rescue MCP::Client::PaginationLimitError => e
    puts "  PaginationLimitError: " + e.message
  end
end
transport.paged_method = "tools/list"
transport.paging = ""

begin
  MCP::Client.new(transport: transport, max_pages: 0)
  puts "accepted"
rescue ArgumentError => e
  puts "ArgumentError: " + e.message
end

puts "-- call_tool"
show_response "by name", client.call_tool(name: "echo_tool", arguments: { message: "日本語テキスト 🍣" })
show_response "by tool", client.call_tool(tool: client.tools[2])
show_response "isError", client.call_tool(name: "boom", arguments: {})
show_response "string keys", client.call_tool(name: "echo_tool", arguments: { "message" => "鍵", "n" => [1, 2.5, nil, true] })
begin
  client.call_tool(name: "missing", arguments: { a: 1 })
  puts "returned"
rescue MCP::Client::ServerError => e
  puts "ServerError: " + e.message + " code=" + JSON.generate(e.code) + " data=" + JSON.generate(e.data)
end
begin
  client.call_tool(name: "raiser")
  puts "returned"
rescue MCP::Client::ServerError => e
  puts "ServerError: " + e.message + " code=" + JSON.generate(e.code) + " data=" + JSON.generate(e.data)
end
begin
  client.call_tool(arguments: { a: 1 })
  puts "returned"
rescue ArgumentError => e
  puts "ArgumentError: " + e.message
end

puts "-- prompts"
show "prompts", client.prompts
show "list_prompts", client.list_prompts.prompts.length
show "get_prompt", client.get_prompt(name: "greeting", arguments: { name: "太郎" })
begin
  client.get_prompt(name: "missing")
  puts "returned"
rescue MCP::Client::ServerError => e
  puts "ServerError: " + e.message + " code=" + JSON.generate(e.code) + " data=" + JSON.generate(e.data)
end

puts "-- resources"
show "resources", client.resources
show "list_resources", client.list_resources.resources.length
show "read_resource", client.read_resource(uri: "file:///readme")
show "resource_templates", client.resource_templates
transport.answer = '{"jsonrpc":"2.0","id":"<id>","result":{"resourceTemplates":[{"uriTemplate":"file:///{path}","name":"files"}],"nextCursor":null,"_meta":{"k":"v"}}}'
page = client.list_resource_templates
show "templates", page.resource_templates
show "next_cursor", page.next_cursor
show "meta", page.meta

puts "-- a server ping and a notification ahead of the answer"
transport.ahead = ['{"jsonrpc":"2.0","id":7,"method":"ping"}',
                   '{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info","data":"x"}}',
                   '{"jsonrpc":"2.0","id":"s-1","method":"roots/list"}',
                   '{"jsonrpc":"2.0","id":8,"method":"ping","params":{}}']
show "ping", client.ping

puts "-- an answer to another id ahead of the answer"
transport.ahead = ['{"jsonrpc":"2.0","id":1,"result":{"other":true}}']
show "ping", client.ping

puts "-- only an answer to an id the client never sent"
transport.answer = '{"jsonrpc":"2.0","id":0,"result":{}}'
begin
  client.ping
  puts "returned"
rescue MCP::Client::RequestHandlerError => e
  puts "RequestHandlerError: " + e.message + " " + JSON.generate(e.request) + " " + e.error_type.to_s
end

puts "-- answers the client cannot use"
transport.answer = '{"jsonrpc":"2.0","id":"<id>","result":[1]}'
begin
  client.ping
  puts "returned"
rescue MCP::Client::ValidationError => e
  puts "ValidationError: " + e.message
end
transport.answer = '{"jsonrpc":"2.0","id":"<id>","result":"x"}'
begin
  client.get_prompt(name: "greeting")
  puts "returned"
rescue MCP::Client::ValidationError => e
  puts "ValidationError: " + e.message
end
transport.answer = '{"jsonrpc":"2.0","id":"<id>"}'
show "no result", client.read_resource(uri: "file:///readme")
transport.answer = '{"jsonrpc":"2.0","id":"<id>","error":"bad"}'
begin
  client.ping
  puts "returned"
rescue MCP::Client::ServerError => e
  puts "ServerError: " + e.message + " code=" + JSON.generate(e.code) + " data=" + JSON.generate(e.data)
end

puts "-- no response object (an HTTP 202 or empty body)"
transport.no_body = true
show "call_tool", client.call_tool(name: "plain")
[["ping", 0], ["list_tools", 1], ["get_prompt", 2], ["read_resource", 3]].each do |pair|
  transport.no_body = true
  begin
    case pair[1]
    when 0 then client.ping
    when 1 then client.list_tools
    when 2 then client.get_prompt(name: "greeting")
    else client.read_resource(uri: "file:///readme")
    end
    puts pair[0] + " returned"
  rescue MCP::Client::ValidationError => e
    puts pair[0] + " ValidationError: " + e.message
  end
end

puts "-- answers to server requests"
show "method_not_found", MCP::Client::Wire.method_not_found(JSON.parse('{"jsonrpc":"2.0","id":"s-1","method":"roots/list"}'))
show "pong", MCP::Client::Wire.pong(JSON.parse('{"jsonrpc":"2.0","id":9,"method":"ping"}'))
['{"jsonrpc":"2.0","id":1e400,"method":"ping"}', '{"jsonrpc":"2.0","id":null,"method":"ping"}',
 '{"jsonrpc":"1.0","id":1,"method":"ping"}', '{"jsonrpc":"2.0","id":1.5,"method":"ping"}',
 '{"jsonrpc":"2.0","id":[1],"method":"ping"}', '{"jsonrpc":"2.0","method":"ping"}'].each do |text|
  puts text + " answerable: " + MCP::Client::Wire.answerable_ping?(JSON.parse(text)).to_s
end

puts "-- connect failures"
fresh = Transport.new(server)
other = MCP::Client.new(transport: fresh)
fresh.answer = '{"jsonrpc":"2.0","id":"<id>","result":{"protocolVersion":"1999-01-01","capabilities":{}}}'
begin
  other.connect(client_info: { name: "mine", version: "1.0" }, protocol_version: "2025-06-18", capabilities: { roots: { listChanged: true } })
  puts "returned"
rescue MCP::Client::RequestHandlerError => e
  puts "RequestHandlerError: " + e.message + " " + JSON.generate(e.request)
end
puts other.connected?
show "server_info", other.server_info
['1e400', '5', '1.5', 'null', 'true', '{"a":"b"}', '[1e400]', '"2025-11-26"'].each do |version|
  fresh.answer = '{"jsonrpc":"2.0","id":"<id>","result":{"protocolVersion":' + version + '}}'
  begin
    other.connect
    puts "returned"
  rescue MCP::Client::RequestHandlerError => e
    puts "RequestHandlerError: " + e.message
  end
end
fresh.answer = '{"jsonrpc":"2.0","id":"<id>","error":{"code":-32603,"message":"Internal error"}}'
begin
  other.connect
  puts "returned"
rescue MCP::Client::RequestHandlerError => e
  puts "RequestHandlerError: " + e.message
end
fresh.answer = '{"jsonrpc":"2.0","id":"<id>","error":5}'
begin
  other.connect
  puts "returned"
rescue MCP::Client::RequestHandlerError => e
  puts "RequestHandlerError: " + e.message
end
fresh.answer = '{"jsonrpc":"2.0","id":"<id>","result":"x"}'
begin
  other.connect
  puts "returned"
rescue MCP::Client::RequestHandlerError => e
  puts "RequestHandlerError: " + e.message
end
begin
  other.connect(protocol_version: "2026-07-28")
  puts "returned"
rescue ArgumentError => e
  puts "ArgumentError: " + e.message
end
show "connect", other.connect(protocol_version: "2025-03-26")
show "protocol_version", other.protocol_version

puts "-- a transport with only send_request"
# As ruby-sdk's, the client skips what such a transport does not define.
# Under Spinel it also makes the client's transport one of two classes.
class Bare
  def initialize(server)
    @server = server
  end

  def send_request(request:)
    JSON.parse(@server.handle_json(JSON.generate(request)).to_s)
  end
end
bare = MCP::Client.new(transport: Bare.new(server))
show "connect", bare.connect
show "connected?", bare.connected?
show "server_info", bare.server_info
show "protocol_version", bare.protocol_version
show "ping", bare.ping

puts "-- close"
transport.close
puts client.connected?
show "server_info", client.server_info

puts "stderr:"
print captured.string
