require "json"
require_relative "j"
require_relative "args"
require_relative "string_keys"
require_relative "tool"
require_relative "prompt"
require_relative "resource"
require_relative "server_session"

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
  # `call(args, server_context)`. Prompts likewise (MCP::Prompt classes or
  # MCP::Prompt::Defined), through `template(args, server_context)` in place
  # of `call`. Resources are MCP::Resource instances.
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

    # The widest Integer id taken, as ruby-sdk's JsonRpcHandler: writing an
    # Integer out takes time that grows faster than its length.
    MAX_INTEGER_ID_BITS = 128

    # A protocol error raised while answering: the code, the generic message
    # and the detail for `data` (sent even when "", as ruby-sdk).
    class RequestError < StandardError
      attr_reader :code, :data

      def initialize(code, message, data)
        super(message)
        @code = code
        @data = data
        @data_object = J.empty_hash
      end

      # `data` as an object, for errors that carry one (empty for none);
      # it takes the place of `data`.
      def data_object
        @data_object
      end
    end

    # Raised for a `resources/read` of a URI that does not exist, by the
    # server or from a `resources_read_handler` block, as ruby-sdk's:
    # Invalid Params with the URI in `data`. The request (ruby-sdk's
    # `ResourceNotFoundError.new(params[:uri], params)`) is taken and unused.
    class ResourceNotFoundError < RequestError
      def initialize(uri, _request = nil)
        super(INVALID_PARAMS, "Resource not found: " + uri.to_s, "")
        @data_object["uri"] = uri.to_s
      end
    end

    # A resource registered by `define_resource`, and its block.
    class DefinedResource
      attr_reader :resource

      def initialize(resource, &block)
        @resource = resource
        @block = block
      end

      # What the block answers for one read.
      def mcp_read(uri, server_context)
        block = @block
        raise NotImplementedError, "Subclasses must implement contents" if block.nil?

        begin
          block.call(uri, server_context)
        rescue LocalJumpError => e
          # `return` in the block, as for Tool::Defined#call.
          raise e unless e.reason == :return

          e.exit_value
        end
      end
    end

    attr_reader :name, :version, :title, :description, :website_url, :instructions,
                :server_context, :capabilities, :resources, :logging_level

    def initialize(name:, version: DEFAULT_VERSION, title: nil, description: nil, website_url: nil,
                   instructions: nil, tools: [], prompts: [], resources: [], server_context: nil,
                   capabilities: nil, validate_tool_call_arguments: true)
      # As ruby-sdk's Configuration, which takes only true or false.
      unless validate_tool_call_arguments == true || validate_tool_call_arguments == false
        raise ArgumentError, "validate_tool_call_arguments must be a boolean"
      end

      @validate_tool_call_arguments = validate_tool_call_arguments == true
      @name = name
      @version = version
      @title = title
      @description = description
      @website_url = website_url
      @instructions = instructions
      @server_context = server_context
      @resources = []
      resources.each { |r| mcp_require_uri_and_name(r) }
      resources.each { |r| @resources << r }
      @defined_resources = {}
      @read_handler = nil
      @capabilities = capabilities.nil? ? mcp_default_capabilities : J.obj(StringKeys.value(capabilities))
      @logging_level = ""
      tools.each { |t| mcp_require_tool_name(t.mcp_name) }
      names = tools.map { |t| t.mcp_name }
      duplicated = names.select { |n| names.count(n) >= 2 }.uniq
      raise ToolNotUnique, duplicated unless duplicated.empty?

      @tools = {}
      tools.each { |t| @tools[t.mcp_name] = t }
      @prompts = {}
      prompts.each { |p| mcp_add_prompt(p) }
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
      mcp_require_tool_name(tool_name)
      raise ToolNotUnique, [tool_name] if @tools.key?(tool_name)

      @tools[tool_name] = tool
      tool
    end

    # The prompts by name.
    def prompts
      @prompts
    end

    # Defines a prompt with MCP::Prompt.define and registers it; returns it. A
    # prompt of a name already registered takes its place, as ruby-sdk.
    def define_prompt(name: nil, title: nil, description: nil, arguments: [], meta: nil, &block)
      prompt = Prompt.define(name: name, title: title, description: description, arguments: arguments, meta: meta, &block)
      mcp_add_prompt(prompt)
      prompt
    end

    # Registers a resource whose `resources/read` answers what the block (it
    # takes the URI and the server context) returns: an
    # MCP::Resource::TextContents, a Hash in wire form, or an Array of them;
    # anything else is one text, its `to_s`, with the resource's mimeType.
    # Returns the resource.
    def define_resource(uri:, name:, title: nil, description: nil, mime_type: nil, &block)
      resource = Resource.new(uri: uri, name: name, title: title, description: description, mime_type: mime_type)
      mcp_require_uri_and_name(resource)
      @resources << resource
      @defined_resources[resource.uri] = DefinedResource.new(resource, &block)
      resource
    end

    # Answers the `resources/read` of every URI no `define_resource` block
    # serves. The block takes the request's params as an MCP::Args
    # (`params.str("uri")`, as ruby-sdk's `params[:uri]`) and the server
    # context, and returns an Array of MCP::Resource::TextContents or of
    # Hashes in wire form (`{ uri:, mimeType:, text: }`, Symbol or String
    # keys), as ruby-sdk. Raise ResourceNotFoundError from it for a URI it
    # does not know.
    def resources_read_handler(&block)
      @read_handler = block
    end

    # One JSON-RPC message or batch in, the answer's JSON text out; "" for
    # none. It keeps no state of the request on the server, so threads may
    # share one.
    # `session` (an MCP::ServerSession) is the connection the message came
    # on, for the state ruby-sdk keeps per connection: only that a second
    # `initialize` is refused. Without one, every message stands alone.
    def handle_json(text, session = nil)
      parsed = J.null
      begin
        parsed = JSON.parse(text)
      rescue StandardError # JSON::ParserError and anything else the parser raises
        return mcp_failure(J.null, false, PARSE_ERROR, "Parse error", "Invalid JSON")
      end

      case J.shape(parsed)
      when "object" then mcp_request(J.obj(parsed), session)
      when "array" then mcp_batch(J.array(parsed), session)
      else mcp_failure(J.null, false, INVALID_REQUEST, "Invalid Request", "Request must be an array or a hash")
      end
    rescue StandardError
      # Last-resort guard, as ruby-sdk: no id, no data.
      mcp_failure(J.null, false, INTERNAL_ERROR, "Internal error", nil)
    end

    private

    # An Integer id wider than MAX_INTEGER_ID_BITS.
    def mcp_oversized_id?(id)
      case id
      when Integer then id.bit_length > MAX_INTEGER_ID_BITS
      else false
      end
    end

    # Refuses a resource whose uri or name is nil, as ruby-sdk's
    # ensure_required_members! (its message names the one it has).
    def mcp_require_uri_and_name(resource)
      uri = resource.uri
      name = resource.name
      missing = []
      missing << "uri" if uri.nil?
      missing << "name" if name.nil?
      return if missing.empty?

      known = ""
      if !uri.nil?
        known = " (" + uri.to_s + ")"
      elsif !name.nil?
        known = " (" + name.to_s + ")"
      end
      verb = missing.size == 1 ? "is" : "are"
      raise ArgumentError, "A resource must have uri and name" + known + ": " + missing.join(", ") + " " + verb + " missing."
    end

    # Refuses a tool without a name, as ruby-sdk's validate!.
    def mcp_require_tool_name(tool_name)
      return unless tool_name.empty?

      raise ArgumentError, "A tool must have a name to be registered. Pass `name:` or use `tool_name` to assign one."
    end

    # A batch, answered as ruby-sdk's JsonRpcHandler.handle: each element in
    # turn, one answer alone, several in an array, "" for none. The answers
    # are JSON texts already, so one that could not be written fails alone.
    def mcp_batch(requests, session)
      return mcp_failure(J.null, false, INVALID_REQUEST, "Invalid Request", "Request is an empty array") if requests.empty?

      answers = []
      requests.each do |request|
        answer =
          if J.shape(request) == "object"
            mcp_request(J.obj(request), session)
          else
            mcp_failure(J.null, false, INVALID_REQUEST, "Invalid Request", "Request must be an object")
          end
        answers << answer unless answer.empty?
      end
      return "" if answers.empty?

      answers.size == 1 ? answers[0] : "[" + answers.join(",") + "]"
    end

    # One request object, checked as ruby-sdk's JsonRpcHandler#process_request.
    def mcp_request(message, session)
      id = message["id"]
      id_shape = J.shape(id)
      # A String id that is not valid UTF-8 cannot be written back, and an
      # Integer one past 128 bits costs too much to write: both are refused,
      # and answered without the id, as ruby-sdk's valid_id?.
      oversized = mcp_oversized_id?(id)
      has_id = (id_shape == "string" && J.str(id).valid_encoding?) || (id_shape == "integer" && !oversized)
      method_value = message["method"]

      problem = ""
      if J.str(message["jsonrpc"]) != "2.0" || J.shape(message["jsonrpc"]) != "string"
        problem = "JSON-RPC version must be 2.0"
      elsif message.key?("id") && id_shape == "null"
        problem = "Request ID must not be null"
      elsif oversized
        problem = "Request ID must be an integer of at most " + MAX_INTEGER_ID_BITS.to_s + " bits"
      elsif message.key?("id") && !has_id
        problem = "Request ID must be a string or an integer"
      elsif J.shape(method_value) != "string" || !J.str(method_value).valid_encoding? || J.str(method_value).start_with?("rpc.")
        problem = "Method name must be a string and not start with \"rpc.\""
      end
      return mcp_failure(id, has_id, INVALID_REQUEST, "Invalid Request", problem) unless problem.empty?

      method_name = J.str(method_value)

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

      result = J.empty_hash
      begin
        result = mcp_dispatch(method_name, J.obj(params_value), params_shape, session)
      rescue RequestError => e
        return mcp_error_answer(id, e)
      rescue JSON::NestingError => e
        # A result nested too deep to write (or holding itself): Internal
        # error with the id and no data, as ruby-sdk's stdio transport
        # answers the generator's error.
        $stderr.puts "MCP " + method_name + " raised " + e.class.name.to_s + ": " + e.message.to_s
        return mcp_failure(id, true, INTERNAL_ERROR, "Internal error", nil)
      rescue StandardError
        # As ruby-sdk: the exception's own message is not sent (CWE-209).
        return mcp_failure(id, true, INTERNAL_ERROR, "Internal error", "Internal error handling " + method_name + " request")
      end
      mcp_success(id, result)
    end

    # The result of one request method. `params` is the request's params
    # when they are an object, else empty; `params_shape` is their JSON type,
    # for the methods that refuse params that are not an object. `session`
    # is the connection's MCP::ServerSession, or nil. Raises RequestError for
    # protocol errors.
    def mcp_dispatch(method, params, params_shape, session)
      capability = mcp_capability_of(method)
      mcp_require_capability(method, capability) unless capability.empty?
      mcp_refuse_non_object_meta(params)

      params_object = params_shape == "object"
      case method
      when "initialize" then mcp_initialize(params, params_object, session)
      when "logging/setLevel" then mcp_set_level(params, params_object)
      when "tools/list"
        mcp_refuse_array_params(params_shape)
        mcp_list_tools
      when "tools/call" then mcp_call_tool(params, params_object)
      when "prompts/list"
        mcp_refuse_array_params(params_shape)
        mcp_list_prompts
      when "prompts/get" then mcp_get_prompt(params, params_object)
      when "resources/list"
        mcp_refuse_array_params(params_shape)
        mcp_list_resources
      when "resources/read" then mcp_read_resource(params, params_object)
      when "resources/templates/list"
        mcp_refuse_array_params(params_shape)
        mcp_list_resource_templates
      else J.empty_hash # ping
      end
    end

    # The capability a served method needs ("" for none); Method not found,
    # data the method name, for a method the server does not serve.
    def mcp_capability_of(method)
      case method
      when "initialize", "ping" then ""
      when "logging/setLevel" then "logging"
      when "tools/list", "tools/call" then "tools"
      when "prompts/list", "prompts/get" then "prompts"
      when "resources/list", "resources/read", "resources/templates/list" then "resources"
      else raise RequestError.new(METHOD_NOT_FOUND, "Method not found", method)
      end
    end

    # As ruby-sdk's refuse_non_object_meta!, on every method served: a
    # `_meta` that is present must be an object (or null).
    def mcp_refuse_non_object_meta(params)
      shape = J.shape(params["_meta"])
      return if shape == "object" || shape == "null"

      text = "Invalid params: _meta must be an object"
      raise RequestError.new(INVALID_PARAMS, text, text)
    end

    # The list methods take params that are absent, null or an object (for
    # a cursor), as ruby-sdk's cursor_from; an array is Invalid params.
    def mcp_refuse_array_params(params_shape)
      raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid params") if params_shape == "array"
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
    def mcp_require_object_params(params_object)
      raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid params") unless params_object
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

    def mcp_initialize(params, params_object, session)
      mcp_require_object_params(params_object)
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

      # As ruby-sdk's init: a connection is initialized once.
      unless session.nil?
        if session.initialized?
          raise RequestError.new(INVALID_REQUEST, "Invalid Request", "Invalid Request: Server already initialized")
        end
      end

      asked = J.str(params["protocolVersion"])
      negotiated = PROTOCOL_VERSIONS.include?(asked) ? asked : LATEST_PROTOCOL_VERSION
      out = J.empty_hash
      out["protocolVersion"] = negotiated
      out["capabilities"] = @capabilities
      out["serverInfo"] = mcp_server_info(negotiated)
      out["instructions"] = @instructions unless @instructions.nil? || negotiated == "2024-11-05"
      session.mcp_mark_initialized unless session.nil?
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

    def mcp_set_level(params, params_object)
      mcp_require_object_params(params_object)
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

    def mcp_call_tool(params, params_object)
      mcp_require_object_params(params_object)
      # A name that is not a String names no tool ("Tool not found: 5").
      tool_name = J.str(params["name"])
      unless J.shape(params["name"]) == "string" && @tools.key?(tool_name)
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

      if @validate_tool_call_arguments
        errors = mcp_argument_errors(tool, tool_name, args)
        return mcp_tool_error("Invalid arguments: " + errors.join(", ")) unless errors.empty?
      end

      mcp_run_tool(tool, tool_name, args)
    end

    # The arguments' schema errors. Fails closed: a validator that raises
    # is answered as a tool that raises.
    def mcp_argument_errors(tool, tool_name, args)
      Tool::Schema.errors!(mcp_schema_for_validation(tool), args.to_h)
    rescue StandardError => e
      $stderr.puts "MCP tool " + tool_name + " raised " + e.class.name.to_s + ": " + e.message.to_s
      raise RequestError.new(INTERNAL_ERROR, "Internal error", "Internal error calling tool " + tool_name)
    end

    # The advertised input schema without its root `$schema`: ruby-sdk
    # checks arguments as 2020-12 whatever dialect the schema names.
    def mcp_schema_for_validation(tool)
      schema = J.obj(tool.mcp_definition["inputSchema"])
      return schema unless schema.key?("$schema")

      copy = J.empty_hash
      schema.each { |k, v| copy[k] = v unless k == "$schema" }
      copy
    end

    # A RequestError the tool raises (ResourceNotFoundError, say) is
    # answered as raised, as ruby-sdk; any other exception is Internal error.
    def mcp_run_tool(tool, tool_name, args)
      tool.call(args, @server_context).mcp_call_result
    rescue RequestError, JSON::NestingError => e
      raise e
    rescue StandardError, NotImplementedError => e
      $stderr.puts "MCP tool " + tool_name + " raised " + e.class.name.to_s + ": " + e.message.to_s
      raise RequestError.new(INTERNAL_ERROR, "Internal error", "Internal error calling tool " + tool_name)
    end

    def mcp_tool_error(text)
      Tool::Response.new([{ "type" => "text", "text" => text }], error: true).mcp_result
    end

    # Indexes a prompt by name; refuses one without a name, as ruby-sdk.
    def mcp_add_prompt(prompt)
      unless prompt.mcp_definition.key?("name")
        raise ArgumentError, "A prompt must have a name to be registered. Pass `name:` or use `prompt_name` to assign one."
      end

      @prompts[prompt.mcp_name] = prompt
    end

    def mcp_list_prompts
      list = J.empty_array
      @prompts.each_value { |p| list << p.mcp_definition }
      out = J.empty_hash
      out["prompts"] = list
      out
    end

    # As ruby-sdk's get_prompt: an unknown prompt and a missing argument are
    # Invalid Params with the descriptive text as both message and data.
    def mcp_get_prompt(params, params_object)
      mcp_require_object_params(params_object)
      prompt_name = J.str(params["name"])
      unless J.shape(params["name"]) == "string" && @prompts.key?(prompt_name)
        raise RequestError.new(INVALID_PARAMS, "Prompt not found " + prompt_name, "Prompt not found " + prompt_name)
      end

      arguments = params["arguments"]
      shape = J.shape(arguments)
      unless shape == "object" || shape == "null"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Invalid arguments: expected an object")
      end

      args = Args.new(J.obj(arguments))
      prompt = @prompts[prompt_name]
      missing = prompt.mcp_required.reject { |k| args.key?(k) }
      unless missing.empty?
        text = "Missing required arguments: " + missing.join(", ")
        raise RequestError.new(INVALID_PARAMS, text, text)
      end

      mcp_run_prompt(prompt, prompt_name, args)
    end

    # A template that raises is answered as ruby-sdk answers any handler
    # that raises: Internal error, "Internal error handling prompts/get
    # request". NotImplementedError (a template never written) too.
    def mcp_run_prompt(prompt, prompt_name, args)
      prompt.template(args, @server_context).mcp_h
    rescue RequestError, JSON::NestingError => e
      raise e
    rescue StandardError, NotImplementedError => e
      $stderr.puts "MCP prompt " + prompt_name + " raised " + e.class.name.to_s + ": " + e.message.to_s
      raise RequestError.new(INTERNAL_ERROR, "Internal error", "Internal error handling prompts/get request")
    end

    def mcp_list_resources
      list = J.empty_array
      @resources.each { |r| list << r.mcp_h }
      out = J.empty_hash
      out["resources"] = list
      out
    end

    # No resource templates are served.
    def mcp_list_resource_templates
      out = J.empty_hash
      out["resourceTemplates"] = J.empty_array
      out
    end

    # As ruby-sdk's validate_resource_read_params!: params must be an object
    # with a String `uri`.
    def mcp_read_resource(params, params_object)
      uri_value = params["uri"]
      unless params_object && J.shape(uri_value) == "string"
        raise RequestError.new(INVALID_PARAMS, "Invalid params", "Missing or invalid uri")
      end

      out = J.empty_hash
      out["contents"] = mcp_resource_contents(J.str(uri_value), params)
      out
    end

    # The wire contents of one read: a `define_resource` block for the URI
    # first, then the `resources_read_handler`. Without either, as ruby-sdk:
    # not found when any resource was defined with a block, else no
    # contents. A result that is not an Array of contents is logged and
    # answered as a handler that raises.
    def mcp_resource_contents(uri, params)
      list = J.empty_array
      defined = @defined_resources[uri]
      handler = @read_handler
      if !defined.nil?
        mcp_defined_contents(defined, uri).each { |c| list << c }
      elsif !handler.nil?
        mcp_handler_contents(handler, Args.new(params)).each { |c| list << mcp_contents_h(c) }
      elsif !@defined_resources.empty?
        raise ResourceNotFoundError, uri
      end
      list
    rescue RequestError, JSON::NestingError => e
      raise e
    rescue StandardError, NotImplementedError => e
      $stderr.puts "MCP resource " + uri + " raised " + e.class.name.to_s + ": " + e.message.to_s
      raise RequestError.new(INTERNAL_ERROR, "Internal error", "Internal error handling resources/read request")
    end

    # The wire contents a `define_resource` block answered.
    def mcp_defined_contents(defined, uri)
      list = J.empty_array
      value = defined.mcp_read(uri, @server_context)
      case value
      when Resource::TextContents then list << value.mcp_h
      when Time then list << mcp_text_h(defined, uri, value.to_s)
      when Hash then list << mcp_contents_h(value)
      when Array then value.each { |item| list << mcp_contents_h(item) }
      else list << mcp_text_h(defined, uri, value.to_s)
      end
      list
    end

    def mcp_text_h(defined, uri, text)
      Resource::TextContents.new(uri: uri, text: text, mime_type: defined.resource.mime_type).mcp_h
    end

    # Calls the read handler; `return` in it as for Tool::Defined#call.
    def mcp_handler_contents(handler, params)
      handler.call(params, @server_context)
    rescue LocalJumpError => e
      raise e unless e.reason == :return

      e.exit_value
    end

    # One item of a read handler's contents: a TextContents, or a Hash sent
    # as it is (keys made Strings). Anything else is refused (logged, and
    # answered Internal error).
    def mcp_contents_h(item)
      case item
      when Resource::TextContents then item.mcp_h
      when Time then raise TypeError, "a resources/read item must be an MCP::Resource::TextContents or a Hash"
      when Hash then J.obj(StringKeys.value(item))
      else raise TypeError, "a resources/read item must be an MCP::Resource::TextContents or a Hash"
      end
    end

    # A result that cannot be written (a String in it is not valid UTF-8,
    # such as one the request carried and a handler repeated, or a value
    # nested too deep) is answered Internal error with the id and no data, as
    # ruby-sdk's internal_error_for.
    def mcp_success(id, result)
      h = J.empty_hash
      h["jsonrpc"] = "2.0"
      h["id"] = id
      h["result"] = result
      JSON.generate(h)
    rescue JSON::GeneratorError, JSON::NestingError
      mcp_failure(id, true, INTERNAL_ERROR, "Internal error", nil)
    end

    # The answer to a RequestError; an object `data` takes the place of the
    # text one.
    def mcp_error_answer(id, error)
      object = error.data_object
      return mcp_failure(id, true, error.code, error.message, error.data) if object.empty?

      data = J.empty_hash
      object.each { |k, v| data[mcp_printable(k)] = mcp_printable(J.str(v)) }
      error_h = mcp_error_object(error.code, error.message)
      error_h["data"] = data
      mcp_write(id, true, error_h)
    end

    # `has_id` false leaves the id out (it could not be read); `data` nil
    # leaves `data` out ("" is sent, as ruby-sdk compacts only nil).
    def mcp_failure(id, has_id, code, message, data)
      error = mcp_error_object(code, message)
      text = data
      error["data"] = mcp_printable(text) unless text.nil?
      mcp_write(id, has_id, error)
    end

    def mcp_error_object(code, message)
      error = J.empty_hash
      error["code"] = code
      error["message"] = mcp_printable(message)
      error
    end

    def mcp_write(id, has_id, error)
      h = J.empty_hash
      h["jsonrpc"] = "2.0"
      h["id"] = id if has_id
      h["error"] = error
      JSON.generate(h)
    rescue JSON::GeneratorError, JSON::NestingError
      mcp_write(id, has_id, mcp_error_object(INTERNAL_ERROR, "Internal error"))
    end

    # Error texts often quote the request, whose Strings need not be valid
    # UTF-8: invalid bytes become U+FFFD, as ruby-sdk's printable_text.
    def mcp_printable(text)
      text.valid_encoding? ? text : text.scrub
    end
  end
end
