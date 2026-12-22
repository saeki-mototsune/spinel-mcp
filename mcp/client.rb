require "json"
require_relative "j"
require_relative "string_keys"

module MCP
  # The client half of ruby-sdk 1.14.0 for the legacy (`initialize`)
  # lifecycle: it builds JSON-RPC requests and reads the answers, and a
  # transport (MCP::Client::Stdio, MCP::Client::HTTP, or an object of your
  # own with the same methods) carries them. As ruby-sdk, the transport
  # performs the handshake in its `connect` and keeps the server's
  # InitializeResult; the client delegates to it.
  #
  # Every request id is a random UUID String. Answers are parsed JSON: Hashes
  # with String keys and polymorphic values (narrow them with MCP::J).
  class Client
    # Upper bound on the pages `tools`, `prompts`, `resources` and
    # `resource_templates` walk, as ruby-sdk.
    MAX_PAGES = 1_000

    # A JSON-RPC error answer: its `message`, `code` and `data`.
    class ServerError < StandardError
      attr_reader :code, :data

      def initialize(message, code:, data: nil)
        super(message)
        @code = code
        @data = data
      end
    end

    # The transport could not get an answer (or the handshake failed).
    # `request` is a Hash with String keys ("method", "params") naming the
    # request that failed; `error_type` a Symbol (`:internal_error`, or
    # `:not_found` for SessionExpiredError); `original_error` the exception
    # underneath, if any.
    class RequestHandlerError < StandardError
      attr_reader :error_type, :original_error, :request

      def initialize(message, request, error_type: :internal_error, original_error: nil)
        super(message)
        @request = request
        @error_type = error_type
        @original_error = original_error
      end
    end

    # The server answered 404 to a request carrying a session id: the session
    # expired, and a new one starts with a fresh `connect`.
    class SessionExpiredError < RequestHandlerError
      def initialize(message, request, original_error: nil)
        super(message, request, error_type: :not_found, original_error: original_error)
      end
    end

    # A success answer whose `result` is missing or not an object where one
    # is required.
    class ValidationError < StandardError; end

    # An all-pages method reached `max_pages` while the server still offered
    # another cursor.
    class PaginationLimitError < StandardError; end

    attr_reader :transport

    # What a transport may leave out (`connect`, `connected?`, `server_info`,
    # `protocol_version`) is asked of its class with `method_defined?`, where
    # ruby-sdk uses `respond_to?`: Spinel 2026.12.22 cannot compile
    # `respond_to?` here once a program's clients hold transports of more
    # than one class.
    def initialize(transport:, max_pages: MAX_PAGES)
      raise ArgumentError, "max_pages must be a positive Integer" unless max_pages.is_a?(Integer) && max_pages > 0

      @transport = transport
      @max_pages = max_pages
    end

    # The server's InitializeResult as the transport keeps it (a Hash), nil
    # before `connect` and after `close`.
    def server_info
      transport.server_info if transport.class.method_defined?(:server_info)
    end

    # The negotiated protocol version, nil before `connect`.
    def protocol_version
      return transport.protocol_version if transport.class.method_defined?(:protocol_version)

      info = server_info
      case info
      when Hash then info["protocolVersion"]
      end
    end

    # The server's capabilities object, nil before `connect`.
    def server_capabilities
      info = server_info
      case info
      when Hash then info["capabilities"]
      end
    end

    # The server's instructions, nil when it gave none.
    def instructions
      info = server_info
      case info
      when Hash then info["instructions"]
      end
    end

    # The `initialize` handshake, performed by the transport: the
    # InitializeResult (a Hash), or nil for a transport without `connect`.
    # A transport already connected returns its cached result.
    def connect(client_info: nil, protocol_version: nil, capabilities: {})
      return unless transport.class.method_defined?(:connect)

      transport.connect(client_info: client_info, protocol_version: protocol_version, capabilities: capabilities)
    end

    # Whether the transport completed the handshake (true for a transport
    # that keeps no such state).
    def connected?
      return transport.connected? if transport.class.method_defined?(:connected?)

      true
    end

    # `ping`: the (empty) result Hash. A result that is not an object (or no
    # response object at all) raises ValidationError.
    def ping
      response = request("ping", J.null)
      result = J.shape(response) == "object" ? J.obj(response)["result"] : J.null
      raise ValidationError, "Response validation failed: missing or invalid `result`" unless J.shape(result) == "object"

      J.obj(result)
    end

    # One page of `tools/list`: a ListToolsResult of MCP::Client::Tool.
    def list_tools(cursor: nil)
      result = result_hash(request("tools/list", cursor_params(cursor)))
      tools = []
      J.array(result["tools"]).each do |entry|
        tool = J.obj(entry)
        tools << Tool.new(
          name: tool["name"],
          title: tool["title"],
          description: tool["description"],
          input_schema: tool["inputSchema"],
          output_schema: tool["outputSchema"],
          annotations: tool["annotations"],
          icons: tool["icons"],
          execution: tool["execution"],
          meta: tool["_meta"]
        )
      end
      ListToolsResult.new(tools: tools, next_cursor: result["nextCursor"], meta: result["_meta"],
                          ttl_ms: result["ttlMs"], cache_scope: result["cacheScope"])
    end

    # Every tool, following `nextCursor` (see `mcp_follow?`).
    def tools
      all = []
      seen = J.empty_array
      cursor = J.null
      pages = 0
      loop do
        page = list_tools(cursor: cursor)
        page.tools.each { |t| all << t }
        pages += 1
        break unless mcp_follow?(page.next_cursor, seen, pages)

        cursor = page.next_cursor
      end
      all
    end

    # One page of `prompts/list`: a ListPromptsResult of prompt objects.
    def list_prompts(cursor: nil)
      result = result_hash(request("prompts/list", cursor_params(cursor)))
      ListPromptsResult.new(prompts: J.array(result["prompts"]), next_cursor: result["nextCursor"],
                            meta: result["_meta"], ttl_ms: result["ttlMs"], cache_scope: result["cacheScope"])
    end

    # Every prompt (an Array of the parsed prompt objects).
    def prompts
      mcp_all_pages("prompts/list", "prompts")
    end

    # One page of `resources/list`: a ListResourcesResult.
    def list_resources(cursor: nil)
      result = result_hash(request("resources/list", cursor_params(cursor)))
      ListResourcesResult.new(resources: J.array(result["resources"]), next_cursor: result["nextCursor"],
                              meta: result["_meta"], ttl_ms: result["ttlMs"], cache_scope: result["cacheScope"])
    end

    # Every resource (an Array of the parsed resource objects).
    def resources
      mcp_all_pages("resources/list", "resources")
    end

    # One page of `resources/templates/list`: a ListResourceTemplatesResult.
    def list_resource_templates(cursor: nil)
      result = result_hash(request("resources/templates/list", cursor_params(cursor)))
      ListResourceTemplatesResult.new(resource_templates: J.array(result["resourceTemplates"]),
                                      next_cursor: result["nextCursor"], meta: result["_meta"],
                                      ttl_ms: result["ttlMs"], cache_scope: result["cacheScope"])
    end

    # Every resource template (an Array of the parsed template objects).
    def resource_templates
      mcp_all_pages("resources/templates/list", "resourceTemplates")
    end

    # `tools/call` by `name:` or by a `tool:` from `tools`; `arguments` (a
    # Hash with Symbol or String keys) is left out when nil. Returns the whole
    # JSON-RPC response Hash, as ruby-sdk: the tool's result is its "result"
    # (a tool error is a result with "isError": true, not an exception). When
    # the transport returns no response object (an HTTP 202 or empty body,
    # where ruby-sdk returns nil) this returns an empty Hash.
    def call_tool(name: nil, tool: nil, arguments: nil)
      params = J.empty_hash
      if !name.nil?
        params["name"] = name
      elsif !tool.nil? && !tool.name.nil?
        params["name"] = tool.name
      else
        raise ArgumentError, "Either `name:` or `tool:` must be provided."
      end
      params["arguments"] = StringKeys.value(arguments) unless arguments.nil?
      J.obj(request("tools/call", params))
    end

    # `resources/read`: the Array of contents (text or blob objects).
    def read_resource(uri:)
      params = J.empty_hash
      params["uri"] = uri
      J.array(result_hash(request("resources/read", params))["contents"])
    end

    # `prompts/get`: the result Hash (description, messages).
    def get_prompt(name:, arguments: nil)
      params = J.empty_hash
      params["name"] = name
      params["arguments"] = StringKeys.value(arguments) unless arguments.nil?
      result_hash(request("prompts/get", params))
    end

    private

    # Sends one request and returns what the transport returned: the
    # response Hash, or (an HTTP 202 or empty body; a transport of your own)
    # something else, which the callers check as ruby-sdk's client does
    # (`is_a?(Hash)` / `result_hash`). A JSON-RPC error answer raises
    # ServerError. `params` is left out when nil.
    def request(method, params)
      body = J.empty_hash
      body["jsonrpc"] = Wire::JSONRPC
      body["id"] = Wire.request_id
      body["method"] = method
      body["params"] = params unless params.nil?
      response = transport.send_request(request: body)
      return response unless J.shape(response) == "object"

      answer = J.obj(response)
      if answer.key?("error")
        error = answer["error"]
        unless J.shape(error) == "object"
          raise ServerError.new("Server returned a malformed JSON-RPC error object", code: J.null)
        end

        e = J.obj(error)
        raise ServerError.new(J.str(e["message"]), code: e["code"], data: e["data"])
      end
      response
    end

    # `{ "cursor" => cursor }`, or nil for the first page.
    def cursor_params(cursor)
      return J.null if cursor.nil?

      params = J.empty_hash
      params["cursor"] = cursor
      params
    end

    # The response's result object: {} when it has none, ValidationError
    # when it is not an object or the response is not an object (as
    # ruby-sdk's result_hash).
    def result_hash(response)
      unless J.shape(response) == "object"
        raise ValidationError, "Response validation failed: missing or invalid `result`"
      end

      result = J.obj(response)["result"]
      return J.empty_hash if result.nil?
      return J.obj(result) if J.shape(result) == "object"

      raise ValidationError, "Response validation failed: missing or invalid `result`"
    end

    # Whether an all-pages walk goes on to `next_cursor`, as ruby-sdk's
    # fetch_all_pages: it stops on the last page or on a cursor already
    # followed (a server that repeats or cycles), and raises
    # PaginationLimitError once `pages` reached `max_pages` with another
    # cursor on offer.
    # Every item under `key` of `method`'s pages, following `nextCursor` (see
    # `mcp_follow?`), as the `list_` methods read them.
    def mcp_all_pages(method, key)
      all = J.empty_array
      seen = J.empty_array
      cursor = J.null
      pages = 0
      loop do
        result = result_hash(request(method, cursor_params(cursor)))
        J.array(result[key]).each { |x| all << x }
        pages += 1
        next_cursor = result["nextCursor"]
        break unless mcp_follow?(next_cursor, seen, pages)

        cursor = next_cursor
      end
      all
    end

    def mcp_follow?(next_cursor, seen, pages)
      return false if next_cursor.nil? || seen.include?(next_cursor)

      if pages >= @max_pages
        raise PaginationLimitError, "Server returned more than " + @max_pages.to_s +
                                    " pages; pass a larger `max_pages:` to `MCP::Client.new` if this is expected."
      end

      seen << next_cursor
      true
    end
  end
end

require_relative "client/tool"
require_relative "client/results"
require_relative "client/wire"
