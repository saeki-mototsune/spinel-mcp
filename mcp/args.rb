require_relative "j"

module MCP
  # The arguments of a tool or prompt call: a parsed JSON object read through
  # MCP::J, so every accessor returns one type whatever the client sent (a
  # missing or wrong-typed value reads as "", 0, 0.0, false, {} or []).
  class Args
    def initialize(hash)
      @hash = hash
    end

    def str(key)
      J.str(@hash[key])
    end

    def int(key)
      J.int(@hash[key])
    end

    def float(key)
      J.float(@hash[key])
    end

    def bool(key)
      J.bool(@hash[key])
    end

    def obj(key)
      J.obj(@hash[key])
    end

    def array(key)
      J.array(@hash[key])
    end

    def key?(key)
      @hash.key?(key)
    end

    def keys
      @hash.keys
    end

    def to_h
      @hash
    end

    # The raw (poly) value, for passing on.
    def [](key)
      @hash[key]
    end
  end
end
