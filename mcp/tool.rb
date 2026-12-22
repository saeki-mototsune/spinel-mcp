require_relative "j"
require_relative "args"
require_relative "string_utils"
require_relative "string_keys"
require_relative "tool/annotations"
require_relative "tool/schema_check"
require_relative "tool/schema"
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
    # The keywords of Annotations.new; any other is refused, as ruby-sdk.
    ANNOTATION_KEYS = ["title", "read_only_hint", "destructive_hint", "idempotent_hint", "open_world_hint"]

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

      # The schema as a Hash, Symbol or String keys, or as keywords
      # (`input_schema(properties: {...}, required: [...])`), as ruby-sdk;
      # the wire form is the same as Tool.define's.
      def input_schema(value = nil)
        @input_schema = mcp_given_schema(value, false) unless value.nil?
        mcp_input_schema
      end

      def output_schema(value = nil)
        @output_schema = mcp_given_output_schema(value) unless value.nil?
        @output_schema
      end

      # The annotations as keywords (or a Hash) of Annotations.new, or an
      # MCP::Tool::Annotations. Returns the MCP::Tool::Annotations.
      def annotations(value = nil)
        @annotations = mcp_given_annotations(value) unless value.nil?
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

      # The input schema in wire form (`input_schema` without an argument
      # reads the same).
      def mcp_input_schema
        stored = @input_schema
        stored.nil? ? mcp_given_schema(nil, false) : stored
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
        input = mcp_given_schema(input_schema, false)
        output = output_schema.nil? ? nil : mcp_given_output_schema(output_schema)
        notes = annotations.nil? ? nil : mcp_given_annotations(annotations)
        extra = meta.nil? ? nil : StringKeys.value(meta)
        entry = mcp_entry(given, title, description, input, output, notes.nil? ? nil : notes.mcp_h, extra)
        Defined.new(entry, title, description, notes, &block)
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

      # A schema Hash, Symbol or String keys, in the wire form as ruby-sdk's
      # Schema#to_h: the dialect first unless given, then the given keys in
      # their order, then the root type when absent. nil (or a value that is
      # not a Hash, which ruby-sdk ignores) is the default, empty schema.
      # Raises ArgumentError, as ruby-sdk, for a schema whose `type`,
      # `required`, `properties` or `items` the JSON Schema metaschema
      # refuses (MCP::Tool::SchemaCheck).
      def mcp_given_schema(schema, output)
        given = J.obj(StringKeys.value(schema))
        errors = SchemaCheck.errors(given)
        raise ArgumentError, "Invalid JSON Schema: " + errors.join(", ") unless errors.empty?

        h = J.empty_hash
        h["$schema"] = SCHEMA_DIALECT unless given.key?("$schema")
        given.each { |k, v| h[k] = v }
        shaped = output ? OUTPUT_ROOT_KEYWORDS.any? { |k| given.key?(k) } : given.key?("type")
        h["type"] = "object" unless shaped
        h
      end

      # An output schema; one that is not a Hash is none, as ruby-sdk
      # ignores it.
      def mcp_given_output_schema(schema)
        return nil unless J.shape(StringKeys.value(schema)) == "object"

        mcp_given_schema(schema, true)
      end

      # Annotations given as a Hash (Symbol or String keys) or as an
      # MCP::Tool::Annotations. As ruby-sdk's `Annotations.new(**hash)`: a key
      # other than the five is an ArgumentError, a hint not given takes its
      # default, and one given as nil is left out.
      def mcp_given_annotations(value)
        case value
        when Annotations then value
        else
          converted = StringKeys.value(value)
          unless J.shape(converted) == "object"
            raise ArgumentError, "annotations must be a Hash or an MCP::Tool::Annotations"
          end

          given = J.obj(converted)
          unknown = given.keys.reject { |k| ANNOTATION_KEYS.include?(k) }
          unless unknown.empty?
            label = unknown.size == 1 ? "unknown keyword: " : "unknown keywords: "
            raise ArgumentError, label + unknown.map { |k| ":" + k }.join(", ")
          end

          title = given.key?("title") && !given["title"].nil? ? J.str(given["title"]) : nil
          Annotations.new(
            title: title,
            read_only_hint: mcp_hint(given, "read_only_hint", false),
            destructive_hint: mcp_hint(given, "destructive_hint", true),
            idempotent_hint: mcp_hint(given, "idempotent_hint", false),
            open_world_hint: mcp_hint(given, "open_world_hint", true)
          )
        end
      end

      # A hint: its default when absent, nil when given as nil, else read as
      # a boolean.
      def mcp_hint(given, key, default)
        return default unless given.key?(key)
        return nil if given[key].nil?

        J.bool(given[key])
      end
    end
  end
end
