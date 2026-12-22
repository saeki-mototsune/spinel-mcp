require_relative "../j"
require_relative "../string_keys"
require_relative "message"

module MCP
  class Prompt
    class Result
      attr_reader :description, :messages, :meta

      def initialize(description: nil, messages: [], meta: nil)
        @description = description
        @messages = messages
        @meta = StringKeys.value(meta)
      end

      # The `prompts/get` result, keys in ruby-sdk's order.
      def mcp_h
        list = J.empty_array
        @messages.each { |m| list << m.mcp_h }
        h = J.empty_hash
        h["description"] = @description unless @description.nil?
        h["messages"] = list
        h["_meta"] = @meta unless @meta.nil?
        h
      end

      def to_h
        mcp_h
      end
    end
  end
end
