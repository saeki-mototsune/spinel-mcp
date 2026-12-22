# mcp -- the official MCP Ruby SDK (server, and client over the legacy lifecycle), for Spinel (and CRuby).
require "json"

module MCP
  VERSION = "0.1.1"
end

require_relative "mcp/j"
require_relative "mcp/args"
require_relative "mcp/string_utils"
require_relative "mcp/content"
require_relative "mcp/tool"
require_relative "mcp/server"
require_relative "mcp/server_session"
require_relative "mcp/prompt"
require_relative "mcp/resource"
require_relative "mcp/stdio_transport"
require_relative "mcp/client"
require_relative "mcp/client/stdio"
