require "mcp"

# MCP::Client::Stdio against real child processes. The client is what is under
# test, so the children are `ruby` running a script given with -e, under
# Spinel as under CRuby: SERVER is this package's own MCP::Server over stdio,
# FAKE a hand-written server that misbehaves on request. Run from the package
# root (as `spin test` does).

SERVER = <<~'RUBY'
  require "mcp"

  class EchoTool < MCP::Tool
    tool_name "echo"
    description "Echoes the message"
    input_schema(properties: { message: { type: "string" } }, required: ["message"])

    def self.call(args, ctx)
      MCP::Tool::Response.new([{ type: "text", text: "echo " + args.str("message") }])
    end
  end

  class EnvTool < MCP::Tool
    tool_name "env"

    # The child inherits no LANG, so its ENV values are binary; json 3
    # refuses to generate those, hence UTF-8 here.
    def self.call(args, ctx)
      text = ["MCP_GIVEN", "MCP_PARENT", "PATH"].map { |k| k + "=" + (k == "PATH" ? (!ENV[k].nil?).to_s : ENV[k].to_s.dup.force_encoding("UTF-8")) }.join(" ")
      MCP::Tool::Response.new([{ type: "text", text: text }])
    end
  end

  $stderr.puts("noise on stderr " * 10_000)
  server = MCP::Server.new(name: "stdio-test", version: "1.0", tools: [EchoTool, EnvTool])
  MCP::Server::Transports::StdioTransport.new(server).open
RUBY

FAKE = <<~'RUBY'
  require "json"
  $stdout.sync = true
  mode = ARGV[0]

  def out(h)
    $stdout.puts(JSON.generate(h))
  end

  while (line = $stdin.gets)
    m = JSON.parse(line)
    id = m["id"]
    case m["method"]
    when "initialize"
      case mode
      when "init-error" then out(jsonrpc: "2.0", id: id, error: { code: -32_000, message: "no thanks" })
      when "init-version" then out(jsonrpc: "2.0", id: id, result: { protocolVersion: "1999-01-01" })
      when "init-noresult" then out(jsonrpc: "2.0", id: id)
      when "init-silent" then nil
      else out(jsonrpc: "2.0", id: id, result: { protocolVersion: "2025-11-25", capabilities: {}, serverInfo: { name: "fake", version: "0" } })
      end
    when "silent" then nil
    when "deaf" then sleep 30 # reads nothing more
    when "exit"
      sleep 0.3
      exit 0
    when "noise"
      out(jsonrpc: "2.0", id: id, method: "ping")
      pong = JSON.parse($stdin.gets)
      out(jsonrpc: "2.0", id: "s2", method: "sampling/createMessage", params: {})
      out(jsonrpc: "2.0", method: "notifications/message", params: { data: "x" })
      out(jsonrpc: "1.0", id: "p", method: "ping")
      $stdout.puts("[1,2]")
      $stdout.puts("42")
      out(jsonrpc: "2.0", id: "someone-else", result: {})
      out(jsonrpc: "2.0", result: {})
      out(jsonrpc: "2.0", id: id, result: { pong: pong })
    when "after"
      # Whatever the client wrote since "noise" would be read here first.
      out(jsonrpc: "2.0", id: id, result: { read: m["method"] })
    when "bad" then $stdout.puts("this is not JSON")
    when "badbytes" then $stdout.puts("\xff{".b)
    when "v1" then out(jsonrpc: "1.0", id: id, result: {})
    when "big" then $stdout.write("x" * 5000)
    when "tail"
      $stdout.write(JSON.generate(jsonrpc: "2.0", id: id, result: { tail: true }))
      $stdout.close
      sleep 0.3
      exit 0
    when "late"
      sleep 2.6
      out(jsonrpc: "2.0", id: id, result: { late: true })
    when "half"
      text = JSON.generate(jsonrpc: "2.0", id: id, result: { text: "\u00E9\u20AC\u65E5\u672C" })
      cut = text.b.index("\xE2".b) + 1
      $stdout.write(text.byteslice(0, cut))
      sleep 0.3
      $stdout.puts(text.byteslice(cut, text.bytesize - cut))
    when "note" then $note = m["params"]
    when "noted" then out(jsonrpc: "2.0", id: id, result: { note: $note })
    end
  end
  if mode == "stubborn"
    trap("TERM", "IGNORE")
    sleep 30
  elsif mode == "lingering"
    sleep 30
  end
RUBY

ROOT = Dir.pwd

def real(env: nil, inherit_env: false)
  MCP::Client::Stdio.new(command: "ruby", args: ["-EUTF-8", "-I", ROOT, "-e", SERVER],
                         env: env, inherit_env: inherit_env, read_timeout: 30)
end

def fake(mode = "ok", read_timeout: 30, max_line_bytes: 4 * 1024 * 1024)
  MCP::Client::Stdio.new(command: "ruby", args: ["-EUTF-8", "-e", FAKE, mode], read_timeout: read_timeout,
                         max_line_bytes: max_line_bytes)
end

def message(method, id)
  h = MCP::J.empty_hash
  h["jsonrpc"] = "2.0"
  h["id"] = id unless id.empty?
  h["method"] = method
  h
end

def call(transport, method)
  response = transport.send_request(request: message(method, "id-" + method))
  puts "  " + method + ": " + JSON.generate(response["result"])
rescue MCP::Client::RequestHandlerError => e
  report(method, e)
end

def report(label, e)
  puts "  " + label + ": " + e.message + " [" + e.error_type.to_s + "] " + JSON.generate(e.request)
end

def outcome(transport, method)
  response = transport.send_request(request: message(method, "id-" + method))
  method + ": " + JSON.generate(response["result"])
rescue MCP::Client::RequestHandlerError => e
  method + ": " + e.message + " " + JSON.generate(e.request)
end

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

puts "arguments"
[0, -1].each do |n|
  MCP::Client::Stdio.new(command: "ruby", max_line_bytes: n)
rescue ArgumentError => e
  puts "  " + e.message
end
[0, -2.5, Float::INFINITY].each do |t|
  MCP::Client::Stdio.new(command: "ruby", read_timeout: t)
rescue ArgumentError => e
  puts "  " + e.message
end
secret = MCP::Client::Stdio.new(command: "srv", args: ["--key", "s3cret"], env: { "API_KEY" => "s3cret" })
puts "  " + secret.inspect
puts "  command=" + secret.command + " args=" + secret.args.length.to_s + " connected=" + secret.connected?.to_s
puts "  server_info=" + secret.server_info.inspect + " protocol_version=" + secret.protocol_version.inspect
secret.close
# As ruby-sdk's, `args: nil` stands for no arguments.
no_args = MCP::Client::Stdio.new(command: "true", args: nil)
puts "  " + no_args.inspect + " args=" + no_args.args.length.to_s
no_args.start
puts "  started without arguments: " + no_args.inspect
no_args.close

puts "a real server"
ENV["MCP_PARENT"] = "from-parent"
transport = real(env: { "MCP_GIVEN" => "given é" })
begin
  transport.send_request(request: message("tools/list", "early"))
rescue RuntimeError => e
  puts "  " + e.message
end
client = MCP::Client.new(transport: transport)
info = client.connect
puts "  " + info["protocolVersion"].to_s + " " + JSON.generate(info["serverInfo"])
puts "  connected=" + client.connected?.to_s + " cached=" + (client.connect == info).to_s
puts "  version=" + client.protocol_version.to_s
puts "  tools=" + client.tools.map { |t| t.name }.join(",")
puts "  " + JSON.generate(client.call_tool(name: "echo", arguments: { message: "こんにちは €" })["result"])
puts "  " + JSON.generate(client.call_tool(name: "env")["result"])
client.ping
long = "é" * 100_000
reply = client.call_tool(name: "echo", arguments: { message: long })
puts "  long reply ok=" + (MCP::J.obj(MCP::J.array(MCP::J.obj(reply["result"])["content"])[0])["text"] == "echo " + long).to_s
started = clock
transport.close
transport.close
puts "  closed: connected=" + transport.connected?.to_s + " server_info=" + transport.server_info.inspect +
     " quick=" + (clock - started < 1.5).to_s

puts "reconnect after close, with the parent's environment"
again = real(inherit_env: true)
2.times do
  again.connect
  r = again.send_request(request: { "jsonrpc" => "2.0", "id" => "e", "method" => "tools/call",
                                    "params" => { "name" => "env" } })
  puts "  " + JSON.generate(r["result"])
  again.close
end

puts "send_notification connects by itself"
auto = fake
auto.send_notification(notification: message("note", ""))
puts "  connected=" + auto.connected?.to_s
call(auto, "noted")
auto.close

puts "what a server sends unasked"
noisy = fake
noisy.connect(client_info: { name: "t", version: "9" })
call(noisy, "noise")
call(noisy, "after")
call(noisy, "half")

puts "bad answers leave the transport usable"
call(noisy, "bad")
call(noisy, "badbytes")
call(noisy, "v1")
call(noisy, "after")
noisy.close

puts "a parse error keeps the original error"
bad = fake
bad.connect
begin
  bad.send_request(request: message("bad", "b"))
rescue MCP::Client::RequestHandlerError => e
  puts "  " + (e.original_error.is_a?(JSON::ParserError)).to_s
end
bad.close

puts "timeouts"
slow = fake("ok", read_timeout: 2)
slow.connect
call(slow, "silent")
slow.close
late = fake("ok", read_timeout: 2)
late.connect
call(late, "late")
sleep 1
call(late, "after")
late.close
hung = fake("init-silent", read_timeout: 1)
begin
  hung.connect
rescue MCP::Client::RequestHandlerError => e
  puts "  " + e.message + " " + e.request["method"].to_s + " connected=" + hung.connected?.to_s
end
hung.close

puts "handshake failures"
["init-error", "init-version", "init-noresult"].each do |mode|
  t = fake(mode)
  begin
    t.connect
  rescue MCP::Client::RequestHandlerError => e
    report(mode, e)
  end
  puts "  connected=" + t.connected?.to_s + " server_info=" + t.server_info.inspect
  t.close
end
begin
  fake.connect(protocol_version: "2026-07-28")
rescue ArgumentError => e
  puts "  " + e.message
end

puts "a server that goes away"
gone = fake
gone.connect
call(gone, "exit")
sleep 0.5
call(gone, "after")
gone.close
tail = fake
tail.connect
call(tail, "tail")
tail.close
mute = MCP::Client::Stdio.new(command: "true")
begin
  mute.connect
rescue MCP::Client::RequestHandlerError => e
  # Exited before the write, during it, or after: which one is a race.
  puts "  true: " + ["Server process has exited", "Failed to write to server process",
                      "Server process closed stdout unexpectedly"].include?(e.message).to_s
end
mute.close
dead = MCP::Client::Stdio.new(command: "sh", args: ["-c", "exit 3"])
dead.start
sleep 0.5
begin
  dead.connect
rescue MCP::Client::RequestHandlerError => e
  report("exited", e)
end
begin
  dead.start
rescue RuntimeError => e
  puts "  " + e.message
end
dead.close

deaf = MCP::Client::Stdio.new(command: "sh", args: ["-c", "exec 0<&-; exec sleep 1"])
deaf.start
sleep 0.3
begin
  deaf.connect
rescue MCP::Client::RequestHandlerError => e
  report("stdin closed", e)
end
deaf.close

puts "a frame over max_line_bytes closes the transport"
big = fake("ok", max_line_bytes: 1000)
big.connect
call(big, "big")
puts "  connected=" + big.connected?.to_s + " server_info=" + big.server_info.inspect
begin
  big.send_request(request: message("after", "a"))
rescue RuntimeError => e
  puts "  " + e.message
end

puts "spawn failures"
["/nonexistent/server", "./README.md"].each do |command|
  t = MCP::Client::Stdio.new(command: command, args: ["x"])
  begin
    t.connect
  rescue MCP::Client::RequestHandlerError => e
    report("spawn", e)
  end
  puts "  connected=" + t.connected?.to_s
  t.close
end

[["ruby", ["a\0b"], nil], ["ru\0by", [], nil], ["ruby", [], { "A" => "b\0c" }]].each do |command, args, env|
  nul = MCP::Client::Stdio.new(command: command, args: args, env: env)
  begin
    nul.start
  rescue MCP::Client::RequestHandlerError => e
    report("nul", e)
  end
  nul.close
end

puts "close from another thread ends a waiting request"
waiting = fake
waiting.connect
thread = Thread.new do
  call(waiting, "silent")
  true
end
sleep 0.5
waiting.close
thread.join

puts "close fails the request in flight and the one queued behind it"
# The second round connects again at once: the queued request must not reach
# the new server process.
[false, true].each do |reconnect|
  shared = fake
  shared.connect
  in_flight = Thread.new { outcome(shared, "silent") }
  sleep 0.3
  queued = Thread.new { outcome(shared, "after") }
  sleep 0.3
  shared.close
  shared.connect if reconnect
  puts "  " + in_flight.value
  puts "  " + queued.value
  call(shared, "after") if reconnect
  shared.close
end

puts "close ends a write that fills the pipe"
# The server reads nothing after "deaf", so the big notification's write
# blocks while it holds the write lock: close must not wait for that lock.
blocked = fake
blocked.connect
blocked.send_notification(notification: message("deaf", ""))
big = message("big", "")
big["params"] = { "text" => "z" * 1_000_000 }
writer = Thread.new do
  blocked.send_notification(notification: big)
  "big: written"
rescue MCP::Client::RequestHandlerError => e
  "big: " + e.message
end
sleep 0.5
started = clock
blocked.close
puts "  " + writer.value + " closed within 5s=" + (clock - started < 5).to_s

puts "close ends a server that will not exit"
["lingering", "stubborn"].each do |mode|
  t = fake(mode)
  other = fake
  t.connect
  other.connect
  started = clock
  other.close
  quick = clock - started < 1.5
  started = clock
  t.close
  waited = clock - started
  puts "  " + mode + ": other closed at once=" + quick.to_s + " waited " + waited.round.to_s + "s"
end
puts "done"
