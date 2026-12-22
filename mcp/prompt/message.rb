require_relative "../j"
require_relative "../content"
require_relative "../string_keys"

module MCP
  class Prompt
    class Message
      attr_reader :role, :content

      # `content` is an MCP::Content::Text or a Hash (Symbol or String keys).
      def initialize(role:, content:)
        @role = role.to_s
        @content = content
      end

      def mcp_h
        h = J.empty_hash
        h["role"] = @role
        item = @content
        case item
        when MCP::Content::Text then h["content"] = item.mcp_content
        else h["content"] = StringKeys.value(item)
        end
        h
      end

      def to_h
        mcp_h
      end
    end
  end
end
