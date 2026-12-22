# mcp -- the server half of the official MCP Ruby SDK, for Spinel (and CRuby).
require "json"

module MCP
  VERSION = "0.1.0"
end

require_relative "mcp/j"
require_relative "mcp/args"
