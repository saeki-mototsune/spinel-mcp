require_relative "j"
require_relative "args"
require_relative "content"
require_relative "string_keys"
require_relative "string_utils"
require_relative "prompt/argument"
require_relative "prompt/message"
require_relative "prompt/result"
require_relative "prompt/defined"

module MCP
  # A prompt is a subclass: the class body describes it with the DSL below and
  # `self.template(args, server_context)` fills it in, returning a
  # Prompt::Result. `define` returns a Prompt::Defined, which answers the same
  # calls. What the server calls on a prompt class held in a variable is
  # `template` or `mcp_`-prefixed, as for MCP::Tool.
  class Prompt
    class << self
      def prompt_name(value = nil)
        @prompt_name = value.to_s unless value.nil?
        mcp_name
      end

      def title(value = nil)
        @title = value unless value.nil?
        @title
      end

      def description(value = nil)
        @description = value unless value.nil?
        @description
      end

      # The declared arguments; [] when none, as ruby-sdk.
      def arguments(value = nil)
        @arguments = value unless value.nil?
        declared = @arguments
        declared.nil? ? [] : declared
      end

      def meta(value = nil)
        @meta = StringKeys.value(value) unless value.nil?
        @meta
      end

      def mcp_name
        given = @prompt_name
        given.nil? ? StringUtils.handle_from_class_name(name.to_s) : given
      end

      # The `prompts/list` entry, keys in ruby-sdk's order. A class with no
      # `prompt_name` and no name of its own (`Class.new(MCP::Prompt)`) has
      # no name, and the server refuses it, as ruby-sdk.
      def mcp_definition
        named = !@prompt_name.nil? || !name.to_s.empty?
        mcp_entry(named ? mcp_name : nil, @title, @description, mcp_argument_list(@arguments), @meta)
      end

      def to_h
        mcp_definition
      end

      # The names of the required arguments.
      def mcp_required
        required = J.array(mcp_definition["arguments"]).select { |a| J.bool(J.obj(a)["required"]) }
        required.map { |a| J.str(J.obj(a)["name"]) }
      end

      def template(args, server_context)
        raise NotImplementedError, "Subclasses must implement template"
      end

      # A prompt without a class of its own: the block is its `template`.
      # Returns a Prompt::Defined, not a Class (see Tool.define).
      def define(name: nil, title: nil, description: nil, arguments: [], meta: nil, &block)
        given = name.nil? ? nil : name.to_s
        extra = meta.nil? ? nil : StringKeys.value(meta)
        Defined.new(mcp_entry(given, title, description, mcp_argument_list(arguments), extra), title, description,
                    arguments.nil? ? [] : arguments, &block)
      end

      # One `prompts/list` entry; nil parts and an empty argument list are
      # left out.
      def mcp_entry(prompt_name, title, description, arguments, meta)
        h = J.empty_hash
        h["name"] = prompt_name unless prompt_name.nil?
        h["title"] = title unless title.nil?
        h["description"] = description unless description.nil?
        h["arguments"] = arguments unless arguments.empty?
        h["_meta"] = meta unless meta.nil?
        h
      end

      private

      def mcp_argument_list(arguments)
        list = J.empty_array
        arguments.each { |a| list << a.mcp_h } unless arguments.nil?
        list
      end
    end
  end
end
