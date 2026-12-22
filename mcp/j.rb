# MCP::J -- narrows the polymorphic values JSON.parse returns into the one
# concrete type each caller wants (ported from an existing Spinel app's J helpers). Under
# Spinel a parsed value is a boxed poly value: it must go through
# `case v when Hash ... when String ...` before a typed method is called on it.
# Every method here does that and returns one type on every path, so callers
# never meet a nil or a wrong-typed value. `case` arms test Time before
# Hash/Array (a Spinel typing rule).
require "json"

module MCP
  module J
    # A typed poly nil.
    def self.null
      JSON.parse("null")
    end

    # A fresh, empty Hash typed like a parsed JSON object (String keys, poly
    # values): seeding it with a parsed value types it Hash[String, untyped].
    # Fresh on every call: callers may add to it.
    def self.empty_hash
      h = { "" => null }
      h.delete("")
      h
    end

    # A fresh, empty Array typed like a parsed JSON array, seeded the same way.
    def self.empty_array
      a = [null]
      a.pop
      a
    end

    # v when it is a JSON object, else a new empty Hash. Named `obj`, not
    # `hash`: a module method `hash` shadows Object#hash under CRuby.
    def self.obj(v)
      case v
      when Time then empty_hash
      when Hash then v
      else empty_hash
      end
    end

    # v when it is a JSON array, else a new empty Array.
    def self.array(v)
      case v
      when Time then empty_array
      when Array then v.to_a
      else empty_array
      end
    end

    # A String: "" for nil, an object or an array, `to_s` for numbers,
    # "true"/"false" for booleans. `v.to_s` rather than `v` in the String
    # branch: returning the narrowed poly value leaves the method untyped
    # under Spinel. The texts it makes are new Strings, never literals
    # (frozen under Spinel), so a caller may change them under both.
    def self.str(v)
      case v
      when nil then String.new
      when String then v.to_s
      when Integer then v.to_s
      when Float then v.to_s
      when true then String.new("true")
      when false then String.new("false")
      else String.new
      end
    end

    # The largest magnitude J.int keeps: 18 digits. Past it the runtimes
    # disagree (CRuby makes a Bignum, Spinel raises or wraps).
    INT_LIMIT = 999_999_999_999_999_999

    # An Integer: a finite Float under 9e18 truncates, a String of at most 18
    # decimal digits (with an optional leading "-") parses; anything else,
    # out-of-range numbers included, is 0.
    def self.int(v)
      case v
      when Integer then v >= -INT_LIMIT && v <= INT_LIMIT ? v.to_i : 0
      when Float then v.finite? && v > -9.0e18 && v < 9.0e18 ? v.to_i : 0
      when String then integer_text?(v.to_s) ? v.to_s.to_i : 0
      else 0
      end
    end

    # A finite Float: an Integer widens, a String goes through `to_f`
    # ("" -> 0.0); Infinity, NaN and anything else are 0.0.
    def self.float(v)
      f = 0.0
      case v
      when Float then f = v.to_f
      when Integer then f = v.to_f
      when String then f = v.to_s.to_f
      end
      f.finite? ? f : 0.0
    end

    # true only for JSON true, the Strings "true"/"1" and a non-zero Integer.
    def self.bool(v)
      case v
      when true then true
      when Integer then v != 0
      when String then v == "true" || v == "1"
      else false
      end
    end

    # The JSON type of a parsed value: "object", "array", "null", "string",
    # "integer", or "other" (floats and booleans).
    def self.shape(v)
      case v
      when Time then "other"
      when Hash then "object"
      when Array then "array"
      when nil then "null"
      when String then "string"
      when Integer then "integer"
      else "other"
      end
    end

    # Optional "-", then 1 to 18 decimal digits (INT_LIMIT). Byte reads, not
    # substrings.
    def self.integer_text?(s)
      n = s.bytesize
      return false if n == 0

      i = s.getbyte(0) == 45 ? 1 : 0 # leading "-"
      return false if i == n || n - i > 18

      while i < n
        b = s.getbyte(i)
        return false unless b >= 48 && b <= 57

        i += 1
      end
      true
    end
  end
end
