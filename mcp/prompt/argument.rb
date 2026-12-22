require_relative "../j"

module MCP
  class Prompt
    class Argument
      attr_reader :name, :title, :description, :required

      def initialize(name:, title: nil, description: nil, required: false)
        @name = name.to_s
        @title = title
        @description = description
        @required = required
      end

      # The wire form, keys in ruby-sdk's order; nil ones are left out
      # (`required: false` stays).
      def mcp_h
        h = J.empty_hash
        h["name"] = @name
        h["title"] = @title unless @title.nil?
        h["description"] = @description unless @description.nil?
        h["required"] = @required unless @required.nil?
        h
      end

      def to_h
        mcp_h
      end
    end
  end
end
