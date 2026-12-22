require "json"
require_relative "../j"

module MCP
  class Tool
    # The definition-time half of Schema (schema.rb): whether ruby-sdk would
    # take a schema as a tool's, and why not.
    module Schema
      # The JSON Schema 2020-12 metaschema, restricted to the keywords above
      # (and `$defs`/`definitions`, which `$ref` reads): the definition-time
      # check is `errors(METASCHEMA, schema)`, as ruby-sdk's. Shaped as
      # json_schemer's, which gives the messages and their order: one branch
      # per vocabulary, so a subschema that is neither an object nor a boolean
      # is reported eight times, and keywords in the metaschema's order. A
      # vocabulary with no supported keyword is only its `type`.
      # `$dynamicRef` to "meta" is written `$ref` to "#". `format` is checked
      # only against this schema (check_format): of `$ref` and of
      # `patternProperties` names; a `pattern` is compiled before.
      METASCHEMA = JSON.parse(<<~'SCHEMA')
        {
          "allOf": [
            { "type": ["object", "boolean"],
              "properties": {
                "$ref": { "type": "string", "format": "uri-reference" },
                "$defs": { "type": "object", "additionalProperties": { "$ref": "#" } } } },
            { "type": ["object", "boolean"],
              "properties": {
                "prefixItems": { "$ref": "#/$defs/schemaArray" },
                "items": { "$ref": "#" },
                "additionalProperties": { "$ref": "#" },
                "properties": { "type": "object", "additionalProperties": { "$ref": "#" } },
                "patternProperties": { "type": "object", "additionalProperties": { "$ref": "#" }, "format": "regex-names" },
                "allOf": { "$ref": "#/$defs/schemaArray" },
                "anyOf": { "$ref": "#/$defs/schemaArray" },
                "oneOf": { "$ref": "#/$defs/schemaArray" },
                "not": { "$ref": "#" } } },
            { "type": ["object", "boolean"] },
            { "type": ["object", "boolean"],
              "properties": {
                "type": { "anyOf": [
                  { "$ref": "#/$defs/simpleTypes" },
                  { "type": "array", "items": { "$ref": "#/$defs/simpleTypes" }, "minItems": 1, "uniqueItems": true } ] },
                "enum": { "type": "array" },
                "multipleOf": { "type": "number", "exclusiveMinimum": 0 },
                "maximum": { "type": "number" },
                "exclusiveMaximum": { "type": "number" },
                "minimum": { "type": "number" },
                "exclusiveMinimum": { "type": "number" },
                "maxLength": { "$ref": "#/$defs/nonNegativeInteger" },
                "minLength": { "$ref": "#/$defs/nonNegativeInteger" },
                "pattern": { "type": "string" },
                "maxItems": { "$ref": "#/$defs/nonNegativeInteger" },
                "minItems": { "$ref": "#/$defs/nonNegativeInteger" },
                "uniqueItems": { "type": "boolean" },
                "maxProperties": { "$ref": "#/$defs/nonNegativeInteger" },
                "minProperties": { "$ref": "#/$defs/nonNegativeInteger" },
                "required": { "type": "array", "items": { "type": "string" }, "uniqueItems": true } } },
            { "type": ["object", "boolean"] },
            { "type": ["object", "boolean"] },
            { "type": ["object", "boolean"] }
          ],
          "type": ["object", "boolean"],
          "properties": {
            "definitions": { "type": "object", "additionalProperties": { "$ref": "#" } }
          },
          "$defs": {
            "schemaArray": { "type": "array", "minItems": 1, "items": { "$ref": "#" } },
            "nonNegativeInteger": { "type": "integer", "minimum": 0 },
            "simpleTypes": { "enum": ["array", "boolean", "integer", "null", "number", "object", "string"] }
          }
        }
      SCHEMA

      # ruby-sdk's limits on a tool schema: how deeply its values nest and
      # how many objects it holds.
      MAX_SCHEMA_DEPTH = 64
      MAX_SUBSCHEMA_COUNT = 10_000

      # Why ruby-sdk would refuse schema as a tool's schema, as the texts
      # after "Invalid JSON Schema: "; empty when it is accepted. In its
      # order: the limits and same-document references over the whole
      # document, then the patterns, then the metaschema.
      def self.definition_errors(schema)
        message = bounds_error(schema)
        message = pattern_error(schema) if message.empty?
        message.empty? ? errors(METASCHEMA, schema) : [message]
      end

      # The first breach of the limits or of the same-document rule, or "";
      # the document is walked in ruby-sdk's order (the last member first).
      def self.bounds_error(schema)
        nodes = J.empty_array
        nodes << schema
        depths = [1]
        count = 0
        until nodes.empty?
          node = nodes.pop
          depth = depths.pop.to_i
          return "nesting exceeds the maximum depth of " + MAX_SCHEMA_DEPTH.to_s + "." if depth > MAX_SCHEMA_DEPTH

          case J.shape(node)
          when "object"
            count += 1
            return "document exceeds the maximum of " + MAX_SUBSCHEMA_COUNT.to_s + " subschema objects." if count > MAX_SUBSCHEMA_COUNT

            h = J.obj(node)
            ["$ref", "$dynamicRef"].each do |k|
              next unless J.shape(h[k]) == "string"

              ref = J.str(h[k])
              return "only same-document " + k + " (starting with '#') is supported, got " + inspect_string(ref) + "." unless ref.start_with?("#")
            end
            h.each_value do |child|
              nodes << child
              depths << depth + 1
            end
          when "array"
            J.array(node).each do |child|
              nodes << child
              depths << depth + 1
            end
          end
        end
        String.new
      end

      # The keywords under which json_schemer compiles a subschema before
      # `pattern`, in its order; the value is a subschema, or an Array or an
      # object of them.
      SUBSCHEMAS = ["$defs", "definitions", "allOf", "anyOf", "oneOf", "not", "if", "then", "else",
                    "dependentSchemas", "prefixItems", "items", "contains", "properties",
                    "patternProperties", "additionalProperties", "propertyNames", "dependencies",
                    "unevaluatedItems", "unevaluatedProperties"]
      SUBSCHEMA_LISTS = ["allOf", "anyOf", "oneOf", "prefixItems"]
      SUBSCHEMA_MAPS = ["$defs", "definitions", "dependentSchemas", "properties", "patternProperties", "dependencies"]

      # The engine's message for the first `pattern` that does not compile,
      # or "". Only called within the limits, which bound the recursion.
      def self.pattern_error(schema)
        return String.new unless J.shape(schema) == "object"

        s = J.obj(schema)
        SUBSCHEMAS.each do |k|
          next unless s.key?(k)

          kw = s[k]
          if SUBSCHEMA_LISTS.include?(k)
            J.array(kw).each do |sub|
              message = pattern_error(sub)
              return message unless message.empty?
            end
          elsif SUBSCHEMA_MAPS.include?(k)
            J.obj(kw).each_value do |sub|
              message = pattern_error(sub)
              return message unless message.empty?
            end
          else
            message = pattern_error(kw)
            return message unless message.empty?
          end
        end
        if J.shape(s["pattern"]) == "string"
          message = compile_error(J.str(s["pattern"]))
          return message unless message.empty?
        end
        s.key?("contentSchema") ? pattern_error(s["contentSchema"]) : String.new
      end

      # Why pattern is refused, or "": the engine's reason, then what
      # ruby-sdk would have compiled. That is the pattern as written when
      # its regexp parser cannot read it, and the rewritten one when it can.
      def self.compile_error(pattern)
        rewritten = ecma(pattern)
        message = engine_error(rewritten)
        return String.new if message.empty?

        written = engine_error(pattern)
        source = pattern
        if parser_reads?(pattern)
          # The rewriting of `\b` does not compile in a lookbehind, so with
          # it only the pattern as written says whether and why it is refused.
          if pattern.include?("\\b") || pattern.include?("\\B")
            return String.new if written.empty?

            message = written
          end
          source = rewritten.split(SPACE_CHARS, -1).join(UPSTREAM_SPACE)
          source = source.split(ASCII_B, -1).join("(?a:\\b)").split(ASCII_NOT_B, -1).join("(?a:\\B)")
        else
          message = written
        end
        # Spinel's engine lacks some Unicode properties CRuby has.
        return String.new if message.empty? || message.include?("is not supported")

        cut = message.index(": /")
        cut.nil? ? message : message[0, cut].to_s + ": /" + quoted(source) + "/"
      end

      # source as CRuby quotes it in a RegexpError's message (Spinel's engine
      # quotes it as it is): as written unless it holds a "/" or an ASCII
      # control character; then "/" is escaped, as are other characters
      # beyond printable ASCII and white space. An escape is copied as is.
      def self.quoted(source)
        chars = source.chars
        return source if chars.none? { |c| c == "/" || c.ord < 32 || c.ord == 127 }

        out = String.new("")
        i = 0
        n = chars.size
        while i < n
          c = chars[i].to_s
          o = c.ord
          if c == "\\" && i + 1 < n
            out << c << chars[i + 1].to_s
            i += 2
            next
          end
          if c == "/"
            out << "\\/"
          elsif (o >= 32 && o < 127) || (o >= 9 && o <= 13)
            out << c
          elsif o < 128
            out << "\\x" << o.to_s(16).upcase.rjust(2, "0")
          elsif o < 0x10000
            out << "\\u" << o.to_s(16).upcase.rjust(4, "0")
          else
            out << "\\u{" << o.to_s(16).upcase << "}"
          end
          i += 1
        end
        out
      end

      # ruby-sdk's white space class (SPACE_CHARS spells it out).
      UPSTREAM_SPACE = "\t\n\v\f\r\uFEFF\\p{Zs}\u2028\u2029"

      # Whether the regexp parser ruby-sdk uses (regexp_parser) reads
      # pattern, asked only of patterns the engine refuses: no unbalanced
      # group or class, quantifier without a target, cut-off escape or
      # unknown group opener.
      QUANTIFIER = /\A(?:[*+?]|\{(?:\d+,?\d*|,\d+)\})/
      GROUP_OPENER = /\A\(\?(?:\#(?:\\.|[^)\\])*\)|[:=!>~]|\((?!\))|<[=!]|<[^>=!0-9\-][^>]*>|'[^'0-9\-][^']*'|(?:[imxdau]+(?:-[imx]*)?|-[imx]*)[:)])/
      POSIX_CLASS = /\A\[:\^?(?:alnum|alpha|ascii|blank|cntrl|digit|graph|lower|print|punct|space|upper|word|xdigit):\]/

      def self.parser_reads?(pattern)
        depth = 0
        set = 0
        target = false
        i = 0
        n = pattern.size
        while i < n
          c = pattern[i].to_s
          rest = pattern[i, n - i].to_s
          if c == "\\"
            size = escape_size(rest)
            return false if size == 0

            i += size
            target = true
          elsif set > 0
            posix = rest[/\A\[:\^?[a-z]*:\]/]
            if !posix.nil?
              return false unless rest.match?(POSIX_CLASS)

              i += posix.size
            else
              set += 1 if c == "["
              set -= 1 if c == "]"
              i += 1
              i += 1 if c == "[" && pattern[i] == "^"
            end
            target = true
          elsif c == "["
            set = 1
            i += 1
            i += 1 if pattern[i] == "^"
            target = true
          elsif c == "("
            opener = rest[GROUP_OPENER]
            if opener.nil?
              return false if rest.start_with?("(?")

              depth += 1
              i += 1
              target = false
            else
              # a comment or an option switch is a whole group
              whole = opener.end_with?(")")
              depth += 1 unless whole
              i += opener.size
              target = false
            end
          elsif c == ")"
            return false if depth == 0

            depth -= 1
            i += 1
            target = true
          elsif c == "|"
            i += 1
            target = false
          else
            quantifier = rest[QUANTIFIER]
            if quantifier.nil?
              i += 1
            else
              return false unless target

              i += quantifier.size
            end
            target = true
          end
        end
        depth == 0 && set == 0
      end

      # The size of the escape rest starts with, or 0 when it is cut off.
      def self.escape_size(rest)
        letter = rest[1]
        return 0 if letter.nil?

        pattern = case letter
                  when "x" then /\A\\x(?:\h|\{\h+\})/
                  when "u" then /\A\\u(?:\h{4}|\{\h+(?: \h+)*\})/
                  when "c" then /\A\\c(?:\\.|[^\\])/m
                  when "C" then /\A\\C-(?:\\.|[^\\])/m
                  when "M" then /\A\\M-(?:\\.|[^\\])/m
                  when "p", "P" then rest[2] == "{" ? /\A\\[pP]\{\^?[^}]*\}/ : /\A\\[pP]/
                  else /\A\\./m
                  end
        found = rest[pattern]
        found.nil? ? 0 : found.size
      end

      def self.engine_error(source)
        Regexp.new(source)
        String.new
      rescue RegexpError => e
        e.message.to_s
      end

      # The engine messages for names ruby-sdk accepts: it only scans a
      # `patternProperties` name for ECMA-262 syntax.
      SCANNED_ONLY = ["target of repeat operator", "upper is smaller than lower", "invalid pattern in look-behind",
                      "invalid backref", "undefined name", "empty range in char class", "empty char-class",
                      "is not supported"]

      def self.bad_name?(name)
        message = engine_error(name)
        !message.empty? && SCANNED_ONLY.none? { |text| message.include?(text) }
      end

      # The metaschema's `format`s; nil when value passes.
      def self.check_format(format, value, loc)
        if format == "uri-reference"
          return nil unless J.shape(value) == "string"
          return nil if J.str(value).match?(FRAGMENT_REFERENCE)

          return Node.new(false, "value at " + where(loc) + " does not match format: uri-reference", false)
        end
        return nil unless J.shape(value) == "object"

        bad = J.obj(value).keys.count { |name| bad_name?(name) }
        return nil if bad == 0

        node = Node.new(false, String.new, false)
        bad.times { node.add(Node.new(false, "value at " + where(loc) + " does not match format: regex", false)) }
        node
      end

      # A URI reference that starts with "#" (bounds_error refuses others).
      FRAGMENT_REFERENCE = /\A#(?:%[0-9A-Fa-f]{2}|[!$&-.0-9:;=@A-Z_a-z~\/?])*\z/
    end
  end
end
