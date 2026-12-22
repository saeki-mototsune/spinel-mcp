require_relative "../j"

module MCP
  class Tool
    # What `Tool.define` returns: it answers the same `mcp_name`,
    # `mcp_definition`, `mcp_required` and `call` as a tool class.
    class Defined
      def initialize(definition, &block)
        @definition = definition
        @block = block
      end

      def mcp_name
        J.str(@definition["name"])
      end

      def mcp_definition
        @definition
      end

      def to_h
        @definition
      end

      def mcp_required
        J.array(J.obj(@definition["inputSchema"])["required"]).map { |v| J.str(v) }
      end

      def call(args, server_context)
        block = @block
        raise NotImplementedError, "Subclasses must implement call" if block.nil?

        block.call(args, server_context)
      end
    end
  end
end
