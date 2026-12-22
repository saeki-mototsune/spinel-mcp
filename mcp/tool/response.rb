require "json"
require_relative "../j"
require_relative "../content"
require_relative "../string_keys"

module MCP
  class Tool
    class Response
      attr_reader :content, :structured_content

      # `content` holds MCP::Content::Text objects or Hashes (Symbol or String
      # keys); it is kept in wire form. nil (or none given) is no content.
      # `error` is read as a boolean, as ruby-sdk's `error?`.
      def initialize(content = nil, error: false, structured_content: nil)
        @content = J.empty_array
        @content_provided = !content.nil?
        unless content.nil?
          content.each do |item|
            case item
            when MCP::Content::Text then @content << item.mcp_content
            else @content << StringKeys.value(item)
            end
          end
        end
        @error = error ? true : false
        @structured_content = StringKeys.value(structured_content)
      end

      def error?
        @error
      end

      # Whether `content` was given (not nil), as ruby-sdk.
      def content_provided?
        @content_provided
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

      # The `tools/call` result as the server sends it: as #mcp_result, and
      # when no content was given, structured content that is not an object
      # is also given as its JSON text, for clients that only read `content`
      # (ruby-sdk's serialize_structured_content_fallback).
      def mcp_call_result
        h = mcp_result
        structured = @structured_content
        return h if structured.nil? || @content_provided || !@content.empty?
        return h if J.shape(structured) == "object"

        item = J.empty_hash
        item["type"] = "text"
        item["text"] = JSON.generate(structured)
        list = J.empty_array
        list << item
        h["content"] = list
        h
      end
    end
  end
end
