require "json"
require "securerandom"
require_relative "../j"
require_relative "../string_keys"

module MCP
  class Client
    # The messages every transport writes and reads the same way, so that
    # MCP::Client::Stdio, MCP::Client::HTTP (and a transport of your own) do
    # not each spell them out: the legacy `initialize` handshake, which a
    # transport performs in its `connect` as ruby-sdk's do, and the answers
    # to what a server sends unasked. Every message is a Hash with String
    # keys, written in the key order ruby-sdk writes.
    module Wire
      JSONRPC = "2.0"
      LATEST_HANDSHAKE_PROTOCOL_VERSION = "2025-11-25"
      SUPPORTED_HANDSHAKE_PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"].freeze
      # Versions of the stateless lifecycle (no handshake), which this client
      # does not speak; `initialize` cannot offer them.
      MODERN_PROTOCOL_VERSIONS = ["2026-07-28"].freeze
      CLIENT_NAME = "mcp-ruby-client"
      METHOD_NOT_FOUND = -32_601
      # The widest Integer id written back, as ruby-sdk's JsonRpcHandler.
      MAX_INTEGER_ID_BITS = 128

      # A fresh request id: a random UUID String, as ruby-sdk.
      def self.request_id
        SecureRandom.uuid
      end

      # The `request` a RequestHandlerError carries: the method and params of
      # the request that failed.
      def self.request_info(method, params)
        h = J.empty_hash
        h["method"] = method
        h["params"] = params
        h
      end

      # The `request` of a RequestHandlerError about the handshake.
      def self.method_info(method)
        h = J.empty_hash
        h["method"] = method
        h
      end

      # The `initialize` request. `client_info` defaults to
      # `{ name: "mcp-ruby-client", version: MCP::VERSION }` and
      # `protocol_version` to LATEST_HANDSHAKE_PROTOCOL_VERSION, as ruby-sdk;
      # both and `capabilities` may have Symbol or String keys. A version of the
      # stateless lifecycle raises ArgumentError, as ruby-sdk's legacy mode.
      def self.initialize_request(client_info, protocol_version, capabilities)
        if !protocol_version.nil? && MODERN_PROTOCOL_VERSIONS.include?(protocol_version)
          raise ArgumentError, "protocol version " + protocol_version.inspect +
                               " cannot be negotiated through the legacy `initialize` handshake; " \
                               "use `mode: :modern` (or `:auto`) instead"
        end

        info = J.empty_hash
        if client_info.nil?
          info["name"] = CLIENT_NAME
          info["version"] = MCP::VERSION
        else
          info = J.obj(StringKeys.value(client_info))
        end
        params = J.empty_hash
        params["protocolVersion"] = protocol_version.nil? ? LATEST_HANDSHAKE_PROTOCOL_VERSION : protocol_version
        params["capabilities"] = StringKeys.value(capabilities)
        params["clientInfo"] = info
        request = J.empty_hash
        request["jsonrpc"] = JSONRPC
        request["id"] = request_id
        request["method"] = "initialize"
        request["params"] = params
        request
      end

      # The InitializeResult in the answer to `initialize`, checked as
      # ruby-sdk does: an error answer, a missing result or a protocol version
      # this client does not support raise RequestHandlerError. A transport
      # keeps it as its `server_info` only when this returns.
      def self.initialize_result(response)
        if response.key?("error")
          error = response["error"]
          message = case error
                    when Time then "malformed JSON-RPC error object"
                    when Hash then J.str(error["message"])
                    else "malformed JSON-RPC error object"
                    end
          raise RequestHandlerError.new("Server initialization failed: " + message, method_info("initialize"))
        end

        result = response["result"]
        unless J.shape(result) == "object"
          raise RequestHandlerError.new("Server initialization failed: missing result in response",
                                        method_info("initialize"))
        end

        info = J.obj(result)
        version = info["protocolVersion"]
        unless SUPPORTED_HANDSHAKE_PROTOCOL_VERSIONS.include?(J.str(version)) && J.shape(version) == "string"
          raise RequestHandlerError.new(
            "Server initialization failed: unsupported protocol version " + inspect_value(version),
            method_info("initialize")
          )
        end

        info
      end

      # The notification a transport sends once `initialize` succeeded.
      def self.initialized_notification
        h = J.empty_hash
        h["jsonrpc"] = JSONRPC
        h["method"] = "notifications/initialized"
        h
      end

      # Whether a parsed frame is a request or a notification from the server
      # (it carries `method`), never the answer to a client request, whatever
      # its id: JSON-RPC id spaces are per sender.
      def self.server_request?(parsed)
        case parsed
        when Time then false
        when Hash then parsed.key?("method")
        else false
        end
      end

      # Whether a server frame is a `ping` request that can be answered: a
      # JSON-RPC 2.0 request whose id can be written back (ruby-sdk's stdio
      # rule).
      def self.answerable_ping?(parsed)
        message = J.obj(parsed)
        message["method"] == "ping" && message["jsonrpc"] == JSONRPC && json_rpc_id?(message["id"])
      end

      # A String, an Integer up to MAX_INTEGER_ID_BITS wide or a finite Float.
      def self.json_rpc_id?(id)
        case id
        when String then id.to_s.valid_encoding?
        when Integer then id.bit_length <= MAX_INTEGER_ID_BITS
        when Float then id.to_f.finite?
        else false
        end
      end

      # The answer to a server `ping`: the empty result.
      def self.pong(parsed)
        h = J.empty_hash
        h["jsonrpc"] = JSONRPC
        h["id"] = J.obj(parsed)["id"]
        h["result"] = J.empty_hash
        h
      end

      # The answer to a server request this client has no handler for, as
      # ruby-sdk's HTTP transport: -32601 "Method not found: <method>".
      def self.method_not_found(parsed)
        message = J.obj(parsed)
        error = J.empty_hash
        error["code"] = METHOD_NOT_FOUND
        error["message"] = "Method not found: " + J.str(message["method"])
        h = J.empty_hash
        h["jsonrpc"] = JSONRPC
        h["id"] = message["id"]
        h["error"] = error
        h
      end

      # Whether a parsed frame answers `request`: an object without `method`
      # whose `id` equals the request's (an Integer never equals a String).
      def self.answers?(parsed, request)
        return false if server_request?(parsed)

        message = J.obj(parsed)
        message.key?("id") && J.shape(message["id"]) == J.shape(request["id"]) && message["id"] == request["id"]
      end

      # A parsed value as ruby-sdk's `inspect` writes it in a message: nil,
      # quoted Strings, numbers (an out-of-range one, parsed as an infinite
      # Float, is "Infinity"), true/false; an object or array is written as
      # JSON, or as "{...}" / "[...]" when JSON cannot write it.
      def self.inspect_value(v)
        case v
        when Time then v.to_s
        when Hash then generate_or(v, "{...}")
        when Array then generate_or(v, "[...]")
        when nil then "nil"
        when String then v.to_s.inspect
        when Float then v.to_f.to_s
        when Integer then v.to_i.to_s
        when true then "true"
        when false then "false"
        else "nil"
        end
      end

      # JSON for v, or `fallback` when JSON cannot write it (a non-finite
      # Float inside).
      def self.generate_or(v, fallback)
        JSON.generate(v)
      rescue StandardError
        fallback
      end
    end
  end
end
