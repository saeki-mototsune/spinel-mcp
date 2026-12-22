require "json"
require "mcp/j"
require "mcp/args"
require "mcp/string_keys"
require "mcp/tool"

module MCP
  # Raised by Server.new / define_tool when two tools share a name; the
  # message as ruby-sdk.
  class ToolNotUnique < StandardError
    def initialize(duplicated_tool_names)
      super("Tool names should be unique. Use `tool_name` to assign unique names to:\n" +
            duplicated_tool_names.join(", ") + "\n")
    end
  end

  # An MCP server: `handle_json` takes one JSON-RPC message's text and returns
  # the answer's text ("" when nothing is to be answered). Errors follow
  # ruby-sdk's JsonRpcHandler: `{"code", "message", "data"}`, and no `id`
  # where the request's id could not be read.
  #
  # Tools are tool classes or MCP::Tool::Defined instances; the server calls
  # them only through `mcp_name`, `mcp_definition`, `mcp_required` and
  # `call(args, server_context)`.
  class Server
    DEFAULT_VERSION = "0.1.0"
    PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    LATEST_PROTOCOL_VERSION = "2025-11-25"
    LOG_LEVELS = ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]

    PARSE_ERROR = -32_700
    INVALID_REQUEST = -32_600
    METHOD_NOT_FOUND = -32_601
    INVALID_PARAMS = -32_602
    INTERNAL_ERROR = -32_603

    # A protocol error raised while answering: the code, the generic message
    # and the detail for `data` ("" for none).
    class RequestError < StandardError
      attr_reader :code, :data

      def initialize(code, message, data)
        super(message)
        @code = code
        @data = data
      end
    end

    attr_reader :name, :version, :title, :description, :website_url, :instructions,
                :server_context, :capabilities, :prompts, :resources, :logging_level

    def initialize(name:, version: DEFAULT_VERSION, title: nil, description: nil, website_url: nil,
                   instructions: nil, tools: [], prompts: [], resources: [], server_context: nil,
                   capabilities: nil)
      @name = name
      @version = version
      @title = title
      @description = description
      @website_url = website_url
      @instructions = instructions
      @server_context = server_context
      @prompts = prompts
      @resources = resources
      @capabilities = capabilities.nil? ? mcp_default_capabilities : J.obj(StringKeys.value(capabilities))
      @logging_level = ""
      @parsed = false
      @params_object = false
      names = tools.map { |t| t.mcp_name }
      duplicated = names.select { |n| names.count(n) >= 2 }.uniq
      raise ToolNotUnique, duplicated unless duplicated.empty?

      @tools = {}
      tools.each { |t| @tools[t.mcp_name] = t }
    end

    # The tools by name.
    def tools
      @tools
    end

    # Defines a tool with MCP::Tool.define and registers it; returns it.
    def define_tool(name: nil, title: nil, description: nil, input_schema: nil, output_schema: nil, annotations: nil, meta: nil, &block)
      tool = Tool.define(name: name, title: title, description: description, input_schema: input_schema,
                         output_schema: output_schema, annotations: annotations, meta: meta, &block)
      tool_name = tool.mcp_name
      raise ToolNotUnique, [tool_name] if @tools.key?(tool_name)

      @tools[tool_name] = tool
      tool
    end

    # One JSON-RPC message in, the answer's JSON text out; "" for none.
    def handle_json(text)
      parsed = mcp_parse(text)
      return mcp_failure(J.null, false, PARSE_ERROR, "Parse error", "Invalid JSON") unless @parsed

      shape = J.shape(parsed)
      # Deliberate difference from ruby-sdk, which still takes batches:
      # protocol 2025-06-18 removed them.
      return mcp_failure(J.null, false, INVALID_REQUEST, "Invalid Request", "Batches are not supported") if shape == "array"
      unless shape == "object"
        return mcp_failure(J.null, false, INVALID_REQUEST, "Invalid Request", "Request must be an array or a hash")
      end

      mcp_request(J.obj(parsed))
    rescue StandardError
      # Last-resort guard, as ruby-sdk: no id, no data.
      mcp_failure(J.null, false, INTERNAL_ERROR, "Internal error", "")
    end

    private

    def mcp_parse(text)
      @parsed = true
      JSON.parse(text)
    rescue StandardError # JSON::ParserError and anything else the parser raises
      @parsed = false
      J.null
    end

    # One request object, checked as ruby-sdk's JsonRpcHandler#process_request.
    def mcp_request(message)
      # A client's response to a request of ours (we send none).
      return "" if !message.key?("method") && (message.key?("result") || message.key?("error"))

      id = message["id"]
      id_shape = J.shape(id)
      has_id = id_shape == "string" || id_shape == "integer"
      method_value = message["method"]
      method_name = J.str(method_value)

      problem = ""
      if J.str(message["jsonrpc"]) != "2.0" || J.shape(message["jsonrpc"]) != "string"
        problem = "JSON-RPC version must be 2.0"
      elsif message.key?("id") && id_shape == "null"
        problem = "Request ID must not be null"
      elsif message.key?("id") && !has_id
        problem = "Request ID must be a string or an integer"
      elsif J.shape(method_value) != "string" || method_name.start_with?("rpc.")
        problem = "Method name must be a string and not start with \"rpc.\""
      end
      return mcp_failure(id, has_id, INVALID_REQUEST, "Invalid Request", problem) unless problem.empty?

      # Past this point an answer needs an id: a notification gets none.
      return "" unless message.key?("id")

      params_value = message["params"]
      params_shape = J.shape(params_value)
      unless params_shape == "object" || params_shape == "array" || params_shape == "null"
        return mcp_failure(id, true, INVALID_PARAMS, "Invalid params", "Method parameters must be an array or an object or null")
      end

      # A notification method sent with an id has no request handler.
      if method_name.start_with?("notifications/")
        return mcp_failure(id, true, METHOD_NOT_FOUND, "Method not found", method_name)
      end

      @params_object = params_shape == "object"
      begin
        mcp_success(id, mcp_dispatch(method_name, J.obj(params_value)))
      rescue RequestError => e
        mcp_failure(id, true, e.code, e.message, e.data)
      rescue StandardError
        # As ruby-sdk: the exception's own message is not sent (CWE-209).
        mcp_failure(id, true, INTERNAL_ERROR, "Internal error", "Internal error handling " + method_name + " request")
      end
    end

    # The result of one request method. Tasks 4-5 add the prompts and
    # resources arms. Raises RequestError for protocol errors.
    def mcp_dispatch(method, params)
      case method
      when "initialize" then mcp_initialize(params)
      when "ping" then J.empty_hash
      when "logging/setLevel"
        mcp_require_capability(method, "logging")
        mcp_set_level(params)
      when "tools/list"
        mcp_require_capability(method, "tools")
        mcp_list_tools
      when "tools/call"
        mcp_require_capability(method, "tools")
        mcp_call_tool(params)
      else
        raise RequestError.new(METHOD_NOT_FOUND, "Method not found", method)
      end
    end

    # A method of a capability the server does not declare answers Method
    # not found, as ruby-sdk.
    def mcp_require_capability(method, capability)
      value = @capabilities[capability]
      return unless value.nil? || value == false

      raise RequestError.new(METHOD_NOT_FOUND, "Method not found",
                             "Server does not support " + capability + " (required for " + method + ")")
    end

    # For methods that read named members of `params`: refuses a request
    # whose params are missing, null or an array.
    def mcp_require_object_params
      raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid params") unless @params_object
    end

    def mcp_default_capabilities
      h = J.empty_hash
      h["tools"] = mcp_list_changed
      h["prompts"] = mcp_list_changed
      h["resources"] = mcp_list_changed
      h["logging"] = J.empty_hash
      h
    end

    def mcp_list_changed
      h = J.empty_hash
      h["listChanged"] = true
      h
    end

    def mcp_initialize(params)
      mcp_require_object_params
      if J.shape(params["protocolVersion"]) != "string"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Missing or invalid protocolVersion")
      end
      if J.shape(params["capabilities"]) != "object"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Missing or invalid capabilities")
      end

      client = params["clientInfo"]
      client_info = J.obj(client)
      if J.shape(client) != "object" || J.shape(client_info["name"]) == "null" || J.shape(client_info["version"]) == "null"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Missing or invalid clientInfo")
      end

      asked = J.str(params["protocolVersion"])
      negotiated = PROTOCOL_VERSIONS.include?(asked) ? asked : LATEST_PROTOCOL_VERSION
      out = J.empty_hash
      out["protocolVersion"] = negotiated
      out["capabilities"] = @capabilities
      out["serverInfo"] = mcp_server_info(negotiated)
      out["instructions"] = @instructions unless @instructions.nil? || negotiated == "2024-11-05"
      out
    end

    # serverInfo in ruby-sdk's key order, without what `version` predates.
    def mcp_server_info(version)
      h = J.empty_hash
      h["description"] = @description unless @description.nil? || version <= "2025-06-18"
      h["name"] = @name
      h["title"] = @title unless @title.nil? || version <= "2025-03-26"
      h["version"] = @version
      h["websiteUrl"] = @website_url unless @website_url.nil? || version <= "2025-03-26"
      h
    end

    def mcp_set_level(params)
      mcp_require_object_params
      level = J.str(params["level"])
      unless J.shape(params["level"]) == "string" && LOG_LEVELS.include?(level)
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid log level " + level)
      end

      @logging_level = level
      J.empty_hash
    end

    def mcp_list_tools
      list = J.empty_array
      @tools.each_value { |t| list << t.mcp_definition }
      out = J.empty_hash
      out["tools"] = list
      out
    end

    def mcp_call_tool(params)
      mcp_require_object_params
      tool_name = J.str(params["name"])
      unless @tools.key?(tool_name)
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Tool not found: " + tool_name)
      end

      arguments = params["arguments"]
      shape = J.shape(arguments)
      unless shape == "object" || shape == "null"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid arguments: expected an object")
      end

      args = Args.new(J.obj(arguments))
      tool = @tools[tool_name]
      missing = tool.mcp_required.reject { |k| args.key?(k) }
      return mcp_tool_error("Missing required arguments: " + missing.join(", ")) unless missing.empty?

      mcp_run_tool(tool, tool_name, args)
    end

    def mcp_run_tool(tool, tool_name, args)
      tool.call(args, @server_context).mcp_result
    rescue StandardError, NotImplementedError => e
      $stderr.puts "MCP tool " + tool_name + " raised " + e.class.name.to_s + ": " + e.message.to_s
      raise RequestError.new(INTERNAL_ERROR, "Internal error", "Internal error calling tool " + tool_name)
    end

    def mcp_tool_error(text)
      Tool::Response.new([{ "type" => "text", "text" => text }], error: true).mcp_result
    end

    def mcp_success(id, result)
      h = J.empty_hash
      h["jsonrpc"] = "2.0"
      h["id"] = id
      h["result"] = result
      JSON.generate(h)
    end

    # `has_id` false leaves the id out (it could not be read); `data` ""
    # leaves `data` out.
    def mcp_failure(id, has_id, code, message, data)
      error = J.empty_hash
      error["code"] = code
      error["message"] = message
      error["data"] = data unless data.empty?
      h = J.empty_hash
      h["jsonrpc"] = "2.0"
      h["id"] = id if has_id
      h["error"] = error
      JSON.generate(h)
    end
  end
end
