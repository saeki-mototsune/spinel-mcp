require_relative "j"

module MCP
  # A resource a server lists: the instance half of ruby-sdk's MCP::Resource.
  class Resource
    attr_reader :uri, :name, :title, :description, :mime_type

    def initialize(uri:, name:, title: nil, description: nil, mime_type: nil)
      @uri = uri
      @name = name
      @title = title
      @description = description
      @mime_type = mime_type
    end

    # The wire form, keys in upstream's order, nil values omitted.
    def mcp_h
      h = J.empty_hash
      h["uri"] = @uri
      h["name"] = @name
      h["title"] = @title unless @title.nil?
      h["description"] = @description unless @description.nil?
      h["mimeType"] = @mime_type unless @mime_type.nil?
      h
    end

    # The text a `resources/read` answer carries for one URI.
    class TextContents
      attr_reader :uri, :text, :mime_type

      def initialize(uri:, text:, mime_type: nil)
        @uri = uri
        @text = text
        @mime_type = mime_type
      end

      def mcp_h
        h = J.empty_hash
        h["uri"] = @uri
        h["mimeType"] = @mime_type unless @mime_type.nil?
        h["text"] = @text
        h
      end
    end
  end
end
