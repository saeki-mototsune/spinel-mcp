require_relative "j"
require_relative "args"
require_relative "string_utils"
require_relative "string_keys"
require_relative "tool/annotations"
require_relative "tool/response"
require_relative "tool/defined"

module MCP
  # A tool is a subclass: the class body describes it with the DSL below and
  # `self.call(args, server_context)` runs it, returning a Tool::Response.
  # `define` returns a Tool::Defined, which answers the same calls.
  # What the server calls on a tool class held in a variable is `call` or
  # `mcp_`-prefixed: under Spinel a builtin-named method such as `to_h` does
  # not dispatch to the class there.
  class Tool
    MAX_LENGTH_OF_NAME = 128
    SCHEMA_DIALECT = "https://json-schema.org/draft/2020-12/schema"
    # Root keywords that already give an output schema its shape, so no
    # `"type": "object"` is added (ruby-sdk's OutputSchema).
    OUTPUT_ROOT_KEYWORDS = ["type", "$ref", "$dynamicRef", "oneOf", "anyOf", "allOf", "not", "if", "const", "enum"]

    class << self
      def tool_name(value = nil)
        unless value.nil?
          @tool_name = value.to_s
          validate_name!(@tool_name)
        end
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

      def input_schema(properties: nil, required: nil)
        @input_schema = mcp_schema(properties, required) unless properties.nil? && required.nil?
        mcp_input_schema
      end

      def output_schema(properties: nil, required: nil)
        @output_schema = mcp_schema(properties, required) unless properties.nil? && required.nil?
        @output_schema
      end

      def annotations(title: nil, read_only_hint: nil, destructive_hint: nil, idempotent_hint: nil, open_world_hint: nil)
        unless title.nil? && read_only_hint.nil? && destructive_hint.nil? && idempotent_hint.nil? && open_world_hint.nil?
          @annotations = Annotations.mcp_build(title, read_only_hint, destructive_hint, idempotent_hint, open_world_hint)
        end
        @annotations
      end

      def meta(value = nil)
        @meta = StringKeys.value(value) unless value.nil?
        @meta
      end

      def mcp_name
        given = @tool_name
        given.nil? ? StringUtils.handle_from_class_name(name.to_s) : given
      end

      # The `tools/list` entry, keys in ruby-sdk's order.
      def mcp_definition
        notes = @annotations
        mcp_entry(mcp_name, @title, @description, mcp_input_schema, @output_schema,
                  notes.nil? ? nil : notes.mcp_h, @meta)
      end

      def to_h
        mcp_definition
      end

      def mcp_required
        J.array(mcp_input_schema["required"]).map { |v| J.str(v) }
      end

      def call(args, server_context)
        raise NotImplementedError, "Subclasses must implement call"
      end

      # A tool without a class of its own: the block is its `call`. Returns a
      # Tool::Defined, not a Class -- under Spinel one `Class.new(MCP::Tool)`
      # call site is a single class, so every `define` would overwrite the last.
      def define(name: nil, title: nil, description: nil, input_schema: nil, output_schema: nil, annotations: nil, meta: nil, &block)
        given = name.to_s
        validate_name!(given) unless name.nil?
        input = input_schema.nil? ? mcp_schema(nil, nil) : mcp_given_schema(input_schema, false)
        output = output_schema.nil? ? nil : mcp_given_schema(output_schema, true)
        notes = annotations.nil? ? nil : mcp_given_annotations(annotations)
        extra = meta.nil? ? nil : StringKeys.value(meta)
        Defined.new(mcp_entry(given, title, description, input, output, notes, extra), &block)
      end

      # The tool name rules of the MCP specification, messages as ruby-sdk.
      def validate_name!(given = @tool_name)
        return if given.nil?

        if given.empty? || given.length > MAX_LENGTH_OF_NAME
          raise ArgumentError, "Tool names should be between 1 and 128 characters in length (inclusive)."
        end

        return if given.match?(/\A[A-Za-z\d_\-.]+\z/)

        raise ArgumentError, "Tool names only allowed characters: uppercase and lowercase ASCII letters (A-Z, a-z), digits (0-9), underscore (_), hyphen (-), and dot (.).\n"
      end

      # One `tools/list` entry; nil parts are left out.
      def mcp_entry(tool_name, title, description, input, output, notes, meta)
        h = J.empty_hash
        h["name"] = tool_name
        h["title"] = title unless title.nil?
        h["description"] = description unless description.nil?
        h["inputSchema"] = input
        h["outputSchema"] = output unless output.nil?
        h["annotations"] = notes unless notes.nil?
        h["_meta"] = meta unless meta.nil?
        h
      end

      private

      # A schema Hash given to `define`, Symbol or String keys, in the wire
      # form as ruby-sdk's Schema#to_h: the dialect first unless given, then
      # the given keys in their order, then the root type when absent.
      def mcp_given_schema(schema, output)
        given = J.obj(StringKeys.value(schema))
        h = J.empty_hash
        h["$schema"] = SCHEMA_DIALECT unless given.key?("$schema")
        given.each { |k, v| h[k] = v }
        shaped = output ? OUTPUT_ROOT_KEYWORDS.any? { |k| given.key?(k) } : given.key?("type")
        h["type"] = "object" unless shaped
        h
      end

      # An annotations Hash given to `define`, Symbol or String keys.
      def mcp_given_annotations(annotations)
        given = J.obj(StringKeys.value(annotations))
        title = given.key?("title") ? J.str(given["title"]) : nil
        Annotations.mcp_build(title, mcp_hint(given, "read_only_hint"), mcp_hint(given, "destructive_hint"),
                              mcp_hint(given, "idempotent_hint"), mcp_hint(given, "open_world_hint")).mcp_h
      end

      # A hint given as true or false; nil when absent, for its default.
      def mcp_hint(given, key)
        return nil unless given.key?(key)

        J.bool(given[key])
      end

      def mcp_input_schema
        stored = @input_schema
        stored.nil? ? mcp_schema(nil, nil) : stored
      end

      # The wire form as ruby-sdk: the dialect first, then the given keys,
      # then the root type.
      def mcp_schema(properties, required)
        h = J.empty_hash
        h["$schema"] = SCHEMA_DIALECT
        h["properties"] = StringKeys.value(properties) unless properties.nil?
        h["required"] = StringKeys.value(required) unless required.nil?
        h["type"] = "object"
        h
      end
    end
  end
end
