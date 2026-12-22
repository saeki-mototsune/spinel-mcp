require "mcp"

args = MCP::Args.new(MCP::J.obj(JSON.parse('{"s":"あ","i":3,"f":1.5,"b":true,"o":{"x":1},"a":[1,2],"n":null,"is":"12"}')))
puts args.str("s")
puts args.int("i")
puts args.int("is")
puts args.float("f")
puts args.float("i")
puts args.bool("b")
puts args.str("missing")
puts args.int("s")
p args.obj("o").keys
puts args.array("a").size
puts args.key?("n")
puts args.key?("zz")
puts args.str("n")

shapes = ["{}", "[]", "null", "\"x\"", "1", "true"].map { |text| MCP::J.shape(JSON.parse(text)) }
puts shapes.join(" ")

p args.keys
puts args.to_h.size
puts JSON.generate(args["o"])
puts JSON.generate(args["zz"])
puts MCP::VERSION
