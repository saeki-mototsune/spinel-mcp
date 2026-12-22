require_relative "../j"
require_relative "../content"
require_relative "../string_keys"

module MCP
  class Tool
    class Response
      attr_reader :content, :structured_content

      # `content` holds MCP::Content::Text objects or Hashes (Symbol or String
      # keys); it is kept in wire form.
      def initialize(content = [], error: false, structured_content: nil)
        @content = J.empty_array
        content.each do |item|
          case item
          when MCP::Content::Text then @content << item.mcp_content
          else @content << StringKeys.value(item)
          end
        end
        @error = error
        @structured_content = StringKeys.value(structured_content)
      end

      def error?
        @error
      end

      def mcp_result
        h = J.empty_hash
        h["content"] = @content
        h["isError"] = @error
        h["structuredContent"] = @structured_content unless @structured_content.nil?
        h
      end

      def to_h
        mcp_result
      end
    end
  end
end
