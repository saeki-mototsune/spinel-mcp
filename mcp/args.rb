require_relative "j"

module MCP
  # The arguments of a tool or prompt call: a parsed JSON object read through
  # MCP::J, so every accessor returns one type whatever the client sent (a
  # missing or wrong-typed value reads as "", 0, 0.0, false, {} or []). A
  # key is a String or a Symbol (`args.str(:who)` reads "who").
  class Args
    def initialize(hash)
      @hash = hash
    end

    def str(key)
      J.str(@hash[key.to_s])
    end

    def int(key)
      J.int(@hash[key.to_s])
    end

    def float(key)
      J.float(@hash[key.to_s])
    end

    def bool(key)
      J.bool(@hash[key.to_s])
    end

    def obj(key)
      J.obj(@hash[key.to_s])
    end

    def array(key)
      J.array(@hash[key.to_s])
    end

    def key?(key)
      @hash.key?(key.to_s)
    end

    def keys
      @hash.keys
    end

    def to_h
      @hash
    end

    # The raw (poly) value, for passing on.
    def [](key)
      @hash[key.to_s]
    end
  end
end
