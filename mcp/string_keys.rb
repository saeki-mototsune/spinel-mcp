require_relative "j"

module MCP
  # Turns a Hash written in Ruby (Symbol keys, Symbol values) into the form
  # JSON.parse would return: String keys and Strings for Symbols, all the way
  # down. `case` arms test Time before Hash/Array (a Spinel typing rule).
  module StringKeys
    def self.value(v)
      case v
      when Time then v.to_s
      when Hash
        h = J.empty_hash
        v.each { |k, x| h[k.to_s] = value(x) }
        h
      when Array
        a = J.empty_array
        v.each { |x| a << value(x) }
        a
      when Symbol then v.to_s
      else v
      end
    end
  end
end
