require_relative "../j"
require_relative "../string_keys"

module MCP
  class Tool
    # What `Tool.define` returns: it answers the same `mcp_name`,
    # `mcp_definition`, `mcp_required` and `call` as a tool class, and the
    # same readers (`tool_name`, `title`, `description`, `input_schema`,
    # `output_schema`, `annotations`, `meta`).
    class Defined
      def initialize(definition, title = nil, description = nil, annotations = nil, &block)
        @definition = definition
        @title = title
        @description = description
        @annotations = annotations
        @block = block
      end

      attr_reader :title, :description, :annotations

      def mcp_name
        J.str(@definition["name"])
      end

      def tool_name
        mcp_name
      end

      # The `tools/list` entry: a copy, so a caller's change to it does not
      # reach the server.
      def mcp_definition
        J.obj(StringKeys.value(@definition))
      end

      def to_h
        mcp_definition
      end

      def input_schema
        J.obj(StringKeys.value(@definition["inputSchema"]))
      end

      # nil when none was given.
      def output_schema
        schema = @definition["outputSchema"]
        schema.nil? ? nil : J.obj(StringKeys.value(schema))
      end

      def meta
        StringKeys.value(@definition["_meta"])
      end

      def mcp_required
        J.array(J.obj(@definition["inputSchema"])["required"]).map { |v| J.str(v) }
      end

      # Runs the block. ruby-sdk makes it a method, so `return` in it gives
      # its value; here a `return` that reaches the call as a LocalJumpError
      # (the block was written in a method that has since returned) does
      # the same. See the README for where `next` is needed instead.
      def call(args, server_context)
        block = @block
        raise NotImplementedError, "Subclasses must implement call" if block.nil?

        begin
          block.call(args, server_context)
        rescue LocalJumpError => e
          raise e unless e.reason == :return

          e.exit_value
        end
      end
    end
  end
end
