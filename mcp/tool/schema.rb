require "json"
require_relative "../j"

module MCP
  class Tool
    # A JSON Schema validator for the practical 2020-12 subset tool schemas
    # use, with json_schemer's messages in json_schemer's order (its
    # "classic" output, as ruby-sdk prints it). Keywords: type, enum, const,
    # required, properties, additionalProperties, patternProperties, items,
    # prefixItems, minItems, maxItems, uniqueItems, minLength, maxLength
    # (code points), pattern, minimum, maximum, exclusiveMinimum,
    # exclusiveMaximum, multipleOf, minProperties, maxProperties, anyOf,
    # oneOf, allOf, not, and same-document $ref ("#", "#/$defs/...",
    # "#/definitions/...", any JSON Pointer into the document). Any other
    # keyword is ignored, as is a keyword whose value has the wrong shape
    # (README: Differences from ruby-sdk).
    #
    # `errors` never raises. A `$ref` that cannot be resolved checks
    # nothing. A `$ref` that does not move into the value is bounded: at one
    # place in the value, a `$ref` to a target already followed there (a
    # cycle such as `{"$ref": "#"}` or two `$defs` naming each other), or
    # one past MAX_REF_CHAIN in a row, checks nothing -- it passes, so under
    # `not` it reads as a match (json_schemer recurses until the stack runs
    # out). Recursion that moves into the value (`items`, `properties`, ...)
    # starts a new chain and is not bounded.
    module Schema
      MAX_REF_CHAIN = 50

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

      # Why pattern is refused, or "": it compiles neither as written nor as
      # rewritten (the rewriting of `\b` does not compile in a lookbehind).
      # Spinel's engine lacks some Unicode properties CRuby has, so those
      # are not refused.
      def self.compile_error(pattern)
        message = engine_error(ecma(pattern))
        return String.new if message.empty? || engine_error(pattern).empty?

        message.include?("is not supported") ? String.new : message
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

      # The checks of one schema or keyword, as json_schemer's Result: valid
      # or not, the message when it is a leaf of the output, the nested
      # results, and whether the output stops here (oneOf matching twice).
      class Node
        def initialize(valid, message, ignore)
          @valid = valid
          @message = message
          @ignore = ignore
          @children = [self]
          @children.pop
        end

        attr_reader :valid, :message, :ignore, :children

        # A nested result that does not change this one's validity.
        def add(node)
          @children << node
        end

        # A nested result this one fails with.
        def adopt(node)
          @children << node
          @valid = false unless node.valid
        end

        # Makes the node invalid with message when a nested result failed.
        def report(message)
          @message = message unless @valid
        end
      end

      # The json_schemer messages for value against schema, in its order;
      # empty when value is valid.
      def self.errors(schema, value)
        found = [String.new]
        found.pop
        begin
          node = check_schema(schema, value, "", schema, fresh_chain, false)
          collect(node, found) unless node.valid
        rescue StandardError
          found.clear
        end
        found
      end

      # json_schemer's classic output: depth first, an invalid result whose
      # nested results are all valid (or that ignores them) is reported.
      def self.collect(node, found)
        failed = node.children.select { |c| !c.valid }
        if node.ignore || failed.empty?
          found << node.message
        else
          failed.each { |c| collect(c, found) }
        end
      end

      # In json_schemer's keyword order (its 2020-12 metaschema's).
      KEYWORDS = ["$ref", "allOf", "anyOf", "oneOf", "not", "prefixItems", "items",
                  "properties", "patternProperties", "additionalProperties", "format", "type", "enum",
                  "const", "multipleOf", "maximum", "exclusiveMaximum", "minimum",
                  "exclusiveMinimum", "maxLength", "minLength", "pattern", "maxItems",
                  "minItems", "uniqueItems", "maxProperties", "minProperties", "required"]

      # A schema's result. `additional` is whether it is an
      # additionalProperties subschema (whose `false` has its own message).
      def self.check_schema(schema, value, loc, root, chain, additional)
        if schema == false
          text = additional ? "object property at " + where(loc) + " is a disallowed additional property" : "value at " + where(loc) + " does not match schema"
          return Node.new(false, text, false)
        end
        node = Node.new(true, String.new, false) # an object schema fails only through a keyword
        return node unless J.shape(schema) == "object"

        s = J.obj(schema)
        evaluated = [String.new]
        evaluated.pop
        prefix_count = -1
        KEYWORDS.each do |k|
          next unless s.key?(k)

          kw = s[k]
          r = nil
          case k
          when "$ref" then r = check_ref(kw, value, loc, root, chain)
          when "allOf", "anyOf", "oneOf" then r = check_list(k, kw, value, loc, root, chain)
          when "not" then r = check_not(kw, value, loc, root, chain)
          when "prefixItems"
            if J.shape(kw) == "array" && J.shape(value) == "array"
              prefix_count = [J.array(kw).size, J.array(value).size].min
              r = check_prefix(J.array(kw), J.array(value), loc, root)
            end
          when "items" then r = check_items(kw, value, prefix_count < 0 ? 0 : prefix_count, loc, root)
          when "properties" then r = check_properties(kw, value, evaluated, loc, root)
          when "patternProperties" then r = check_pattern_properties(kw, value, evaluated, loc, root)
          when "additionalProperties" then r = check_additional(kw, value, evaluated, loc, root)
          when "format" then r = check_format(J.str(kw), value, loc) if root.equal?(METASCHEMA)
          else r = check_leaf(k, kw, value, loc)
          end
          node.adopt(r) unless r.nil?
        end
        node
      end

      # `where` in json_schemer's message form.
      def self.where(loc)
        loc.empty? ? "root" : "`" + loc + "`"
      end

      def self.join(loc, token)
        loc + "/" + token.gsub("~", "~0").gsub("/", "~1")
      end

      # The $refs followed at one place in the value: empty again when
      # evaluation moves into a member of the value.
      def self.fresh_chain
        chain = [String.new]
        chain.pop
        chain
      end

      def self.check_ref(ref, value, loc, root, chain)
        return nil unless J.shape(ref) == "string"

        key = J.str(ref)
        return nil if chain.include?(key) || chain.size >= MAX_REF_CHAIN

        target = resolve(key, root)
        return nil if target.nil?

        additional = target[1] == true
        longer = chain.dup
        longer << key
        check_schema(target[0], value, loc, root, longer, additional)
      end

      # [schema, additional] for a same-document reference, or nil. As
      # json_schemer, the fragment is %-decoded (and "+" read as a space),
      # then walked as a JSON Pointer, and must end at a schema.
      def self.resolve(ref, root)
        return nil unless ref.start_with?("#")

        pointer = decode(ref[1, ref.size - 1].to_s)
        return nil if pointer.nil?
        return [root, false] if pointer.empty?
        return nil unless pointer.start_with?("/")

        tokens = pointer[1, pointer.size - 1].to_s.split("/", -1).map { |t| t.gsub("~1", "/").gsub("~0", "~") }
        node = root
        state = "schema" # schema | map | list | value (a keyword whose value is no schema) | unknown
        additional = false
        tokens.each do |t|
          case J.shape(node)
          when "object"
            h = J.obj(node)
            return nil unless h.key?(t)

            node = h[t]
          when "array"
            return nil unless J.integer_text?(t) && !t.start_with?("-")

            a = J.array(node)
            i = t.to_i
            return nil if i >= a.size

            node = a[i]
          else
            return nil
          end
          additional = false
          case state
          when "schema"
            if ["not", "items", "contains", "if", "then", "else", "propertyNames", "unevaluatedItems", "unevaluatedProperties"].include?(t)
              state = "schema"
            elsif t == "additionalProperties"
              state = "schema"
              additional = true
            elsif ["properties", "patternProperties", "$defs", "definitions", "dependentSchemas"].include?(t)
              state = "map"
            elsif ["allOf", "anyOf", "oneOf", "prefixItems"].include?(t)
              state = "list"
            elsif KEYWORDS.include?(t) || ["$id", "$schema", "$anchor", "$dynamicAnchor", "$dynamicRef", "$comment", "$vocabulary", "dependentRequired", "dependencies", "maxContains", "minContains", "format", "contentEncoding", "contentMediaType", "contentSchema", "readOnly", "writeOnly", "x-error"].include?(t)
              state = "value"
            else
              state = "unknown"
            end
          when "map", "list" then state = "schema"
          when "unknown" then state = "unknown"
          else return nil
          end
        end
        return nil unless state == "schema" || state == "unknown"

        [node, additional]
      end

      # %XX decoded and "+" as a space, as URI.decode_www_form_component;
      # nil for a malformed escape.
      def self.decode(text)
        return text unless text.include?("%") || text.include?("+")

        bytes = [0]
        bytes.pop
        i = 0
        n = text.bytesize
        while i < n
          b = text.getbyte(i)
          if b == 37 # %
            return nil if i + 2 >= n

            h = hex(text.getbyte(i + 1))
            l = hex(text.getbyte(i + 2))
            return nil if h < 0 || l < 0

            bytes << h * 16 + l
            i += 3
          else
            bytes << (b == 43 ? 32 : b)
            i += 1
          end
        end
        out = bytes.pack("C*").force_encoding("UTF-8")
        out.valid_encoding? ? out : nil
      end

      def self.hex(b)
        return -1 if b.nil?
        return b - 48 if b >= 48 && b <= 57
        return b - 55 if b >= 65 && b <= 70
        return b - 87 if b >= 97 && b <= 102

        -1
      end

      def self.check_list(k, kw, value, loc, root, chain)
        return nil unless J.shape(kw) == "array"

        kids = J.array(kw).map { |sub| check_schema(sub, value, loc, root, chain, false) }
        passed = kids.count { |c| c.valid }
        case k
        when "allOf"
          node = Node.new(passed == kids.size, "value at " + where(loc) + " does not match all `allOf` schemas", false)
        when "anyOf"
          node = Node.new(passed > 0, "value at " + where(loc) + " does not match any `anyOf` schemas", false)
        else
          node = Node.new(passed == 1, "value at " + where(loc) + " does not match exactly one `oneOf` schema", passed > 1)
        end
        kids.each { |c| node.add(c) }
        node
      end

      def self.check_not(kw, value, loc, root, chain)
        sub = check_schema(kw, value, loc, root, chain, false)
        node = Node.new(!sub.valid, "value at " + where(loc) + " matches `not` schema", false)
        sub.children.each { |c| node.add(c) }
        node
      end

      def self.check_prefix(list, items, loc, root)
        node = Node.new(true, String.new, false)
        items.each_with_index do |item, i|
          break if i >= list.size

          r = check_schema(list[i], item, join(loc, i.to_s), root, fresh_chain, false)
          node.adopt(r)
        end
        finish(node, "array items at " + where(loc) + " do not match corresponding `prefixItems` schemas")
      end

      def self.check_items(kw, value, offset, loc, root)
        return nil unless J.shape(value) == "array"

        node = Node.new(true, String.new, false)
        J.array(value).each_with_index do |item, i|
          next if i < offset

          r = check_schema(kw, item, join(loc, i.to_s), root, fresh_chain, false)
          node.adopt(r)
        end
        finish(node, "array items at " + where(loc) + " do not match `items` schema")
      end

      def self.check_properties(kw, value, evaluated, loc, root)
        return nil unless J.shape(value) == "object" && J.shape(kw) == "object"

        obj = J.obj(value)
        node = Node.new(true, String.new, false)
        J.obj(kw).each do |name, sub|
          next unless obj.key?(name)

          evaluated << name
          r = check_schema(sub, obj[name], join(loc, name), root, fresh_chain, false)
          node.adopt(r)
        end
        finish(node, "object properties at " + where(loc) + " do not match corresponding `properties` schemas")
      end

      def self.check_pattern_properties(kw, value, evaluated, loc, root)
        return nil unless J.shape(value) == "object" && J.shape(kw) == "object"

        obj = J.obj(value)
        node = Node.new(true, String.new, false)
        J.obj(kw).each do |pattern, sub|
          obj.each do |name, v|
            next unless matches?(pattern, name)

            evaluated << name
            r = check_schema(sub, v, join(loc, name), root, fresh_chain, false)
            node.adopt(r)
          end
        end
        finish(node, "object properties at " + where(loc) + " do not match corresponding `patternProperties` schemas")
      end

      def self.check_additional(kw, value, evaluated, loc, root)
        return nil unless J.shape(value) == "object"

        node = Node.new(true, String.new, false)
        J.obj(value).each do |name, v|
          next if evaluated.include?(name)

          r = check_schema(kw, v, join(loc, name), root, fresh_chain, true)
          node.adopt(r)
        end
        finish(node, "object properties at " + where(loc) + " do not match `additionalProperties` schema")
      end

      def self.finish(node, message)
        node.report(message)
        node
      end

      TYPE_NAMES = ["null", "boolean", "number", "integer", "string", "array", "object"]

      # The keywords that check value itself; nil when kw does not apply.
      def self.check_leaf(k, kw, value, loc)
        at = where(loc)
        case k
        when "type"
          if J.shape(kw) == "string"
            t = J.str(kw)
            text = TYPE_NAMES.include?(t) ? "value at " + at + " is not " + article(t) : "value at " + at + " is not one of the types: " + t
            return Node.new(type?(t, value), text, false)
          end
          return nil unless J.shape(kw) == "array"

          ok = J.array(kw).any? { |t| J.shape(t) != "string" || type?(J.str(t), value) }
          Node.new(ok, "value at " + at + " is not one of the types: " + ruby_inspect(kw), false)
        when "enum"
          return nil unless J.shape(kw) == "array"

          Node.new(J.array(kw).any? { |x| same?(x, value, false) }, "value at " + at + " is not one of: " + ruby_inspect(kw), false)
        when "const"
          Node.new(same?(kw, value, false), "value at " + at + " is not: " + text(kw), false)
        when "multipleOf"
          return nil unless number?(kw) && number?(value)
          return nil if float(kw) == 0.0 # json_schemer raises ZeroDivisionError

          Node.new(multiple?(value, kw), "number at " + at + " is not a multiple of: " + text(kw), false)
        when "maximum", "exclusiveMaximum", "minimum", "exclusiveMinimum"
          return nil unless number?(kw) && number?(value)

          c = compare(value, kw)
          ok = case k
               when "maximum" then c <= 0
               when "exclusiveMaximum" then c < 0
               when "minimum" then c >= 0
               else c > 0
               end
          words = { "maximum" => "greater than", "exclusiveMaximum" => "greater than or equal to",
                    "minimum" => "less than", "exclusiveMinimum" => "less than or equal to" }
          Node.new(ok, "number at " + at + " is " + words[k].to_s + ": " + text(kw), false)
        when "maxLength", "minLength"
          return nil unless number?(kw) && J.shape(value) == "string"

          c = compare_count(J.str(value).size, kw)
          ok = k == "maxLength" ? c <= 0 : c >= 0
          Node.new(ok, "string length at " + at + " is " + (k == "maxLength" ? "greater" : "less") + " than: " + text(kw), false)
        when "pattern"
          return nil unless J.shape(kw) == "string" && J.shape(value) == "string"

          re = regexp(J.str(kw))
          return nil if re.nil?

          Node.new(re.match?(J.str(value)), "string at " + at + " does not match pattern: " + J.str(kw), false)
        when "maxItems", "minItems"
          return nil unless number?(kw) && J.shape(value) == "array"

          c = compare_count(J.array(value).size, kw)
          ok = k == "maxItems" ? c <= 0 : c >= 0
          Node.new(ok, "array size at " + at + " is " + (k == "maxItems" ? "greater" : "less") + " than: " + text(kw), false)
        when "uniqueItems"
          return nil unless J.shape(value) == "array"
          return Node.new(true, String.new, false) if kw == false

          Node.new(unique?(J.array(value)), "array items at " + at + " are not unique", false)
        when "maxProperties", "minProperties"
          return nil unless number?(kw) && J.shape(value) == "object"

          c = compare_count(J.obj(value).size, kw)
          ok = k == "maxProperties" ? c <= 0 : c >= 0
          Node.new(ok, "object size at " + at + " is " + (k == "maxProperties" ? "greater" : "less") + " than: " + text(kw), false)
        when "required"
          return nil unless J.shape(kw) == "array" && J.shape(value) == "object"

          obj = J.obj(value)
          missing = J.array(kw).select { |x| !(J.shape(x) == "string" && obj.key?(J.str(x))) }
          Node.new(missing.empty?, "object at " + at + " is missing required properties: " + missing.map { |x| join_text(x) }.join(", "), false)
        end
      end

      def self.article(t)
        case t
        when "null" then "null"
        when "integer" then "an integer"
        when "array" then "an array"
        when "object" then "an object"
        else "a " + t
        end
      end

      def self.number?(v)
        case v
        when true, false then false
        when Integer, Float then true
        else false
        end
      end

      def self.type?(t, v)
        s = J.shape(v)
        case t
        when "null" then s == "null"
        when "boolean" then v == true || v == false
        when "number" then number?(v)
        when "integer"
          return true if s == "integer"

          return false unless number?(v)

          f = float(v)
          f.finite? && f % 1.0 == 0.0
        when "string", "array", "object" then s == t
        else true
        end
      end

      # a <=> b for two numbers: exact for two Integers, as Floats otherwise.
      def self.compare(a, b)
        case a
        when Integer
          case b
          when Integer then return a.to_i <=> b.to_i
          end
        end
        x = float(a)
        y = float(b)
        x < y ? -1 : (x > y ? 1 : 0)
      end

      # A number as a Float, Infinity kept (J.float makes it 0.0): JSON's
      # 1e400 is Infinity.
      def self.float(v)
        case v
        when Integer then v.to_f
        when Float then v.to_f
        else 0.0
        end
      end

      def self.compare_count(n, b)
        case b
        when Integer then n <=> b.to_i
        else
          y = float(b)
          n.to_f < y ? -1 : (n.to_f > y ? 1 : 0)
        end
      end

      # Equal as Ruby's == (strict false: 1 == 1.0) or eql? (strict true).
      def self.same?(a, b, strict)
        sa = J.shape(a)
        sb = J.shape(b)
        if number?(a) && number?(b)
          return false if strict && sa != sb

          return compare(a, b) == 0
        end
        return false unless sa == sb

        case sa
        when "object"
          x = J.obj(a)
          y = J.obj(b)
          return false unless x.size == y.size

          x.all? { |k, v| y.key?(k) && same?(v, y[k], strict) }
        when "array"
          x = J.array(a)
          y = J.array(b)
          return false unless x.size == y.size

          x.each_with_index.all? { |v, i| same?(v, y[i], strict) }
        when "string" then J.str(a) == J.str(b)
        when "null" then true
        else a == b # true / false
        end
      end

      def self.unique?(list)
        list.each_with_index do |a, i|
          j = i + 1
          while j < list.size
            return false if same?(a, list[j], true)

            j += 1
          end
        end
        true
      end

      # BigDecimal(value.to_s).modulo(by).zero?, as json_schemer: exact on
      # the decimal texts of both numbers.
      def self.multiple?(value, by)
        # BigDecimal: Infinity modulo anything is NaN, x modulo Infinity is x.
        return false unless float(value).finite?
        return true if float(value) == 0.0
        return false unless float(by).finite?

        a = decimal(J.str(value))
        b = decimal(J.str(by))

        e = a[1] < b[1] ? a[1] : b[1]
        divisor_digits = b[0].size + b[1] - e
        if divisor_digits > 17
          return false if a[0].size + a[1] - e < divisor_digits

          q = float(value) / float(by)
          return q.finite? && q % 1.0 == 0.0
        end
        divisor = (b[0] + "0" * (b[1] - e)).to_i
        r = 0
        (a[0] + "0" * (a[1] - e)).each_char { |c| r = (r * 10 + c.to_i) % divisor }
        r == 0
      end

      # [digits, exponent] for a number's text (Integer#to_s or Float#to_s):
      # digits without leading zeros or sign ("0" for zero), value =
      # digits * 10**exponent.
      def self.decimal(text)
        t = text.start_with?("-") ? text[1, text.size - 1].to_s : text
        exp = 0
        cut = t.index("e")
        unless cut.nil?
          exp = t[cut + 1, t.size - cut - 1].to_s.to_i
          t = t[0, cut].to_s
        end
        dot = t.index(".")
        unless dot.nil?
          exp -= t.size - dot - 1
          t = t[0, dot].to_s + t[dot + 1, t.size - dot - 1].to_s
        end
        t = t.sub(/\A0+/, "")
        while t.size > 1 && t.end_with?("0")
          t = t[0, t.size - 1].to_s
          exp += 1
        end
        t = "0" if t.empty?
        [t, exp]
      end

      # A keyword value as `#{value}` writes it: a String as it is, nil as
      # "", an Array or Hash as Ruby 3.3's inspect.
      def self.text(v)
        case J.shape(v)
        when "string" then J.str(v)
        when "null" then String.new
        when "object", "array" then ruby_inspect(v)
        else J.str(v)
        end
      end

      # A missing key as Array#join writes it.
      def self.join_text(v)
        return J.array(v).map { |x| join_text(x) }.join(", ") if J.shape(v) == "array"

        text(v)
      end

      # Ruby 3.3's inspect of a JSON value, with a UTF-8 locale.
      def self.ruby_inspect(v)
        case J.shape(v)
        when "null" then "nil"
        when "string" then inspect_string(J.str(v))
        when "array" then "[" + J.array(v).map { |x| ruby_inspect(x) }.join(", ") + "]"
        when "object"
          "{" + J.obj(v).map { |k, x| inspect_string(k) + "=>" + ruby_inspect(x) }.join(", ") + "}"
        else J.str(v)
        end
      end

      ESCAPES = { "\"" => "\\\"", "\\" => "\\\\", "\n" => "\\n", "\t" => "\\t", "\r" => "\\r",
                  "\f" => "\\f", "\v" => "\\v", "\b" => "\\b", "\a" => "\\a", "\e" => "\\e" }

      def self.inspect_string(s)
        out = String.new("\"")
        chars = s.chars
        chars.each_with_index do |c, i|
          o = c.ord
          if ESCAPES.key?(c)
            out << ESCAPES[c].to_s
          elsif c == "#" && i + 1 < chars.size && ["{", "$", "@"].include?(chars[i + 1])
            out << "\\#"
          elsif o < 0x20 || (o >= 0x7f && o <= 0x9f) || o == 0x2028 || o == 0x2029 || o == 0xfffe || o == 0xffff
            out << "\\u" << o.to_s(16).upcase.rjust(4, "0")
          else
            out << c
          end
        end
        out << "\""
        out
      end

      # pattern compiled as upstream's ECMA-262 reading, or nil when it
      # does not compile.
      def self.regexp(pattern)
        Regexp.new(ecma(pattern))
      rescue RegexpError, StandardError
        nil
      end

      def self.matches?(pattern, name)
        re = regexp(pattern)
        !re.nil? && re.match?(name)
      end

      SPACE_CHARS = "\t\n\v\f\r\uFEFF \u00A0\u1680\u2000-\u200A\u202F\u205F\u3000\u2028\u2029"
      DOT = "[^\n\r\u2028\u2029]"

      # ruby-sdk's EcmaPattern: `^` and `$` (outside a lookbehind) match only
      # at the ends of the input, `.` matches any character but a line
      # terminator, `\s`/`\S` are ECMA-262's white space, `\b`/`\B` are
      # ASCII. The rest is copied as written.
      def self.ecma(pattern)
        chars = pattern.chars
        out = String.new
        groups = [false] # true for a lookbehind
        groups.pop
        behind = 0
        in_class = 0
        i = 0
        n = chars.size
        while i < n
          c = chars[i]
          if c == "\\"
            d = i + 1 < n ? chars[i + 1] : ""
            if d == "s" || d == "S"
              out << (d == "s" ? "[" : "[^") << SPACE_CHARS << "]"
            elsif in_class == 0 && (d == "b" || d == "B")
              out << (d == "b" ? ASCII_B : ASCII_NOT_B)
            elsif (d == "p" || d == "P") && i + 2 < n && chars[i + 2] == "{"
              j = i
              while j < n && chars[j] != "}"
                out << chars[j]
                j += 1
              end
              out << "}" if j < n
              i = j + 1
              next
            else
              out << c << d
            end
            i += 2
            next
          end
          if in_class > 0
            if c == "["
              in_class += 1
            elsif c == "]"
              in_class -= 1
            end
            out << c
            i += 1
            next
          end
          case c
          when "["
            in_class = 1
            out << c
            i += 1
            if i < n && chars[i] == "^"
              out << "^"
              i += 1
            end
            if i < n && chars[i] == "]"
              out << "]"
              i += 1
            end
            next
          when "("
            if i + 3 < n && chars[i + 1] == "?" && chars[i + 2] == "<" && (chars[i + 3] == "=" || chars[i + 3] == "!")
              quantified = i + 6 < n && ["*", "+", "?", "{"].include?(chars[i + 6])
              if behind == 0 && i + 5 < n && chars[i + 4] == "$" && chars[i + 5] == ")" && !quantified
                out << (chars[i + 3] == "=" ? "\\z" : "(?!\\z)")
                i += 6
                next
              end
              groups << true
              behind += 1
              out << "(?<" << chars[i + 3]
              i += 4
              next
            end
            groups << false
            out << c
          when ")"
            behind -= 1 if !groups.empty? && groups.pop == true
            out << c
          when "^" then out << "\\A"
          when "$" then out << (behind == 0 ? "\\z" : "$")
          when "." then out << DOT
          else out << c
          end
          i += 1
        end
        out
      end

      WORD = "[A-Za-z0-9_]"
      # ASCII \b and \B, spelled out: upstream writes `(?a:\b)`, which
      # Spinel's engine does not read (and its `\b` is not ASCII).
      ASCII_B = "(?:(?<=" + WORD + ")(?!" + WORD + ")|(?<!" + WORD + ")(?=" + WORD + "))"
      ASCII_NOT_B = "(?:(?<=" + WORD + ")(?=" + WORD + ")|(?<!" + WORD + ")(?!" + WORD + "))"
    end
  end
end
