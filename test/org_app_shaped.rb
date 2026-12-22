require "mcp"

# A server shaped like a production app's: read-only tools over one organization's
# data, the org fixed in server_context, tools only, String-keyed schemas
# (the form a port built from parsed JSON writes). One server per org.

INSTRUCTIONS = "Read-only access. Start with list_projects to get project ids."

def project_schema
  { "properties" => { "project_id" => { "type" => "integer" } }, "required" => ["project_id"] }
end

def build_server(org_id)
  server = MCP::Server.new(
    name: "org-app", version: "1.0", instructions: INSTRUCTIONS,
    server_context: { "org_id" => org_id }, capabilities: { "tools" => {} }
  )
  server.define_tool(
    name: "list_projects", description: "Projects of the organization",
    input_schema: { "properties" => {} },
    annotations: { "read_only_hint" => true, "destructive_hint" => false, "open_world_hint" => false }
  ) do |args, ctx|
    org = MCP::J.int(MCP::J.obj(ctx)["org_id"])
    MCP::Tool::Response.new([{ "type" => "text", "text" => "projects of org " + org.to_s }])
  end
  server.define_tool(
    name: "list_issues", description: "Issues of one project",
    input_schema: project_schema,
    annotations: { "read_only_hint" => true, "destructive_hint" => false, "open_world_hint" => false }
  ) do |args, ctx|
    org = MCP::J.int(MCP::J.obj(ctx)["org_id"])
    text = "issues of org " + org.to_s + " project " + args.int("project_id").to_s
    MCP::Tool::Response.new([{ "type" => "text", "text" => text }])
  end
  server
end

def call(server, id, name, arguments)
  server.handle_json('{"jsonrpc":"2.0","id":' + id.to_s + ',"method":"tools/call","params":{"name":"' + name +
                     '","arguments":' + arguments + "}}")
end

first = build_server(5)
second = build_server(9)

puts first.handle_json('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}')
puts "[" + first.handle_json('{"jsonrpc":"2.0","method":"notifications/initialized"}') + "]"
puts first.handle_json('{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
puts call(first, 3, "list_projects", "{}")
puts call(first, 4, "list_issues", '{"project_id":4}')
puts call(first, 5, "list_issues", "{}")
puts first.handle_json('{"jsonrpc":"2.0","id":6,"method":"prompts/list"}')
puts first.handle_json('{"jsonrpc":"2.0","id":7,"method":"resources/list"}')
puts first.handle_json('{"jsonrpc":"2.0","id":8,"method":"ping"}')

# The second org's server answers with its own org.
puts call(second, 1, "list_issues", '{"project_id":4}')
puts call(first, 9, "list_issues", '{"project_id":4}')
