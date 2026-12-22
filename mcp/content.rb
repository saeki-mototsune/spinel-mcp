require_relative "j"

module MCP
  module Content
    class Text
      attr_reader :text

      def initialize(text)
        @text = text
      end

      # The wire form, built in a poly-valued Hash so it sits in a content
      # array beside Hashes the user wrote.
      def mcp_content
        h = J.empty_hash
        h["text"] = @text
        h["type"] = "text"
        h
      end

      def to_h
        mcp_content
      end
    end
  end
end
