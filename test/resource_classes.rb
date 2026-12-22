require "mcp"
require "mcp/resource"

full = MCP::Resource.new(
  uri: "file:///readme",
  name: "readme",
  title: "説明書",
  description: "プロジェクトの説明",
  mime_type: "text/markdown"
)
minimal = MCP::Resource.new(uri: "db://rows", name: "rows")

[full, minimal].each do |r|
  puts r.uri
  puts r.name
  puts JSON.generate(r.mcp_h)
end
puts full.title
puts full.description
puts full.mime_type
puts minimal.title.nil?
puts minimal.description.nil?
puts minimal.mime_type.nil?

typed = MCP::Resource::TextContents.new(uri: "file:///readme", text: "# 読んでね\n本文", mime_type: "text/markdown")
plain = MCP::Resource::TextContents.new(uri: "db://rows", text: "")
[typed, plain].each do |c|
  puts c.uri
  puts c.text
  puts JSON.generate(c.mcp_h)
end
puts typed.mime_type
puts plain.mime_type.nil?
