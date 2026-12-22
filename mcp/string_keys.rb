require "json"
require_relative "j"

module MCP
  # Turns a Hash written in Ruby (Symbol keys, Symbol values) into the form
  # JSON.parse would return: String keys and Strings for Symbols, all the way
  # down. `case` arms test Time before Hash/Array (a Spinel typing rule).
  module StringKeys
    # As JSON.generate's default max_nesting: a value nested deeper (or one
    # that holds itself) could not be written anyway, and following it would
    # overflow the stack.
    MAX_DEPTH = 100

    def self.value(v)
      convert(v, 0)
    end

    def self.convert(v, depth)
      case v
      when Time then v.to_s
      when Hash
        too_deep(depth)
        h = J.empty_hash
        v.each { |k, x| h[k.to_s] = convert(x, depth + 1) }
        h
      when Array
        too_deep(depth)
        a = J.empty_array
        v.each { |x| a << convert(x, depth + 1) }
        a
      when Symbol then v.to_s
      else v
      end
    end

    # Raises JSON::NestingError, as JSON.generate would, past MAX_DEPTH.
    def self.too_deep(depth)
      return if depth < MAX_DEPTH

      raise JSON::NestingError, "nesting of " + (depth + 1).to_s + " is too deep"
    end
  end
end
