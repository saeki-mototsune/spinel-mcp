require_relative "../j"
require_relative "../string_keys"

module MCP
  class Prompt
    # What `Prompt.define` returns: it answers the same `mcp_name`,
    # `mcp_definition`, `mcp_required` and `template` as a prompt class, and
    # the same readers (`prompt_name`, `title`, `description`, `arguments`,
    # `meta`).
    class Defined
      def initialize(definition, title = nil, description = nil, arguments = [], &block)
        @definition = definition
        @title = title
        @description = description
        @arguments = arguments
        @block = block
      end

      attr_reader :title, :description, :arguments

      def mcp_name
        J.str(@definition["name"])
      end

      def prompt_name
        mcp_name
      end

      # The `prompts/list` entry: a copy, so a caller's change to it does
      # not reach the server.
      def mcp_definition
        J.obj(StringKeys.value(@definition))
      end

      def to_h
        mcp_definition
      end

      def meta
        StringKeys.value(@definition["_meta"])
      end

      def mcp_required
        required = J.array(@definition["arguments"]).select { |a| J.bool(J.obj(a)["required"]) }
        required.map { |a| J.str(J.obj(a)["name"]) }
      end

      # Runs the block; `return` in it as for Tool::Defined#call.
      def template(args, server_context)
        block = @block
        raise NotImplementedError, "Subclasses must implement template" if block.nil?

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
