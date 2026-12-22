require "mcp"

# The server to spawn: the examples/stdio binary, or the path given.
transport = MCP::Client::Stdio.new(command: ARGV[0] || "../stdio/build/bin/stdio", read_timeout: 10)
client = MCP::Client.new(transport: transport)

begin
  client.connect
  client.tools.each { |tool| puts MCP::J.str(tool.name) }

  response = client.call_tool(name: "example_tool", arguments: { message: "Hello" })
  MCP::J.array(MCP::J.obj(response["result"])["content"]).each do |item|
    puts MCP::J.str(MCP::J.obj(item)["text"])
  end
ensure
  transport.close
end
