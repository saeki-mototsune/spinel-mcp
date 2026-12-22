require "json"
require_relative "../j"

module MCP
  class Tool
    # The part of ruby-sdk's JSON Schema metaschema check that is done here:
    # in the root schema and the schemas under `items` and `properties`, all
    # the way down, `items` and each property must be a schema (an object or
    # a boolean), `properties` an object, `type` one of the seven type names
    # (or a non-empty Array of distinct ones), and `required` an Array of
    # distinct Strings. The messages are json_schemer's, in its order. Any
    # other keyword is not checked (README: Differences from ruby-sdk).
    module SchemaCheck
      TYPES = ["array", "boolean", "integer", "null", "number", "object", "string"]
      TYPES_TEXT = "[\"array\", \"boolean\", \"integer\", \"null\", \"number\", \"object\", \"string\"]"
      SCHEMA_TYPES_TEXT = "[\"object\", \"boolean\"]"

      # The messages for a schema in String-keyed form; empty when it passes.
      def self.errors(schema)
        found = []
        check_node(schema, "", found)
        found
      end

      def self.check_node(schema, path, found)
        check_subschema(schema["items"], path + "/items", found) if schema.key?("items")
        if schema.key?("properties")
          properties = schema["properties"]
          if J.shape(properties) == "object"
            J.obj(properties).each { |k, v| check_subschema(v, path + "/properties/" + pointer(k), found) }
          else
            found << "value at `" + path + "/properties` is not an object"
          end
        end
        check_type(schema["type"], path + "/type", found) if schema.key?("type")
        check_required(schema["required"], path + "/required", found) if schema.key?("required")
      end

      # A subschema: an object, checked in turn, or a boolean. json_schemer
      # reports anything else once per vocabulary, eight times.
      def self.check_subschema(v, path, found)
        if J.shape(v) == "object"
          check_node(J.obj(v), path, found)
        elsif !(v == true || v == false)
          8.times { found << "value at `" + path + "` is not one of the types: " + SCHEMA_TYPES_TEXT }
        end
      end

      def self.check_type(v, path, found)
        if J.shape(v) == "string"
          return if TYPES.include?(J.str(v))

          found << "value at `" + path + "` is not one of: " + TYPES_TEXT
          found << "value at `" + path + "` is not an array"
        elsif J.shape(v) == "array"
          list = J.array(v)
          bad = []
          list.each_with_index do |t, i|
            bad << i unless J.shape(t) == "string" && TYPES.include?(J.str(t))
          end
          duplicated = !distinct?(list)
          return if bad.empty? && !list.empty? && !duplicated

          found << "value at `" + path + "` is not one of: " + TYPES_TEXT
          bad.each { |i| found << "value at `" + path + "/" + i.to_s + "` is not one of: " + TYPES_TEXT }
          found << "array size at `" + path + "` is less than: 1" if list.empty?
          found << "array items at `" + path + "` are not unique" if duplicated
        else
          found << "value at `" + path + "` is not one of: " + TYPES_TEXT
          found << "value at `" + path + "` is not an array"
        end
      end

      def self.check_required(v, path, found)
        unless J.shape(v) == "array"
          found << "value at `" + path + "` is not an array"
          return
        end

        list = J.array(v)
        list.each_with_index do |name, i|
          found << "value at `" + path + "/" + i.to_s + "` is not a string" unless J.shape(name) == "string"
        end
        found << "array items at `" + path + "` are not unique" unless distinct?(list)
      end

      # Whether no two members are equal as JSON.
      def self.distinct?(list)
        texts = list.map { |x| JSON.generate(x) }
        texts.uniq.size == texts.size
      end

      # A key as a JSON Pointer token.
      def self.pointer(key)
        key.gsub("~", "~0").gsub("/", "~1")
      end
    end
  end
end
