require_relative "../j"

module MCP
  class Prompt
    # What `Prompt.define` returns: it answers the same `mcp_name`,
    # `mcp_definition`, `mcp_required` and `template` as a prompt class.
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
        required = J.array(@definition["arguments"]).select { |a| J.bool(J.obj(a)["required"]) }
        required.map { |a| J.str(J.obj(a)["name"]) }
      end

      def template(args, server_context)
        block = @block
        raise NotImplementedError, "Subclasses must implement template" if block.nil?

        block.call(args, server_context)
      end
    end
  end
end
