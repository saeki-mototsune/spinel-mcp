# Opt-in: `require "mcp"` does not load this file (nor net/http, uri and
# socket); a program that talks HTTP adds `require "mcp/client/http"`.
require "json"
require "net/http"
require "uri"
require_relative "../client"
require_relative "sse"

module MCP
  class Client
    # The Streamable HTTP transport of ruby-sdk 1.14.0's client, on the
    # legacy (`initialize`) lifecycle, over the standard library's net/http
    # in place of Faraday. Every message is a POST to `url`; the server
    # answers with a JSON body, an SSE stream (`text/event-stream`) carrying
    # the response, or 202 Accepted. The session id and protocol version the
    # server gives in its answer to `initialize` go out with every later
    # request, and `close` ends the session with a DELETE.
    #
    # Server requests that arrive on a stream are answered: `ping` with the
    # empty result, anything else with -32601 Method not found. Server
    # notifications are ignored. There is no OAuth, no standing GET
    # listener and no resumption of a stream that ends early (SEP-1699).
    #
    # An https URL needs OpenSSL: CRuby's net/http loads it, while a Spinel
    # program must `require "openssl"` (or "net/https") itself, which links
    # the system libssl; without it the request fails with a
    # RequestHandlerError whose original_error says so.
    class HTTP
      ACCEPT_HEADER = "application/json, text/event-stream"
      SESSION_ID_HEADER = "Mcp-Session-Id"
      PROTOCOL_VERSION_HEADER = "MCP-Protocol-Version"
      METHOD_HEADER = "Mcp-Method"
      NAME_HEADER = "Mcp-Name"

      # Upper bound in bytes on one message from the server (an SSE event or
      # a JSON body) held while a response is read, as ruby-sdk.
      MAX_MESSAGE_BYTES = 4 * 1024 * 1024

      # What an exchange that reads no stream does with a server request: it
      # never meets one.
      IGNORE_REQUEST = ->(message) {}

      # The server answered with an HTTP error status (400 or above). It is
      # the `original_error` of the RequestHandlerError that reports it, as
      # Faraday's error is in ruby-sdk.
      class StatusError < StandardError
        attr_reader :status

        def initialize(status)
          super("the server responded with status " + status.to_s)
          @status = status
        end
      end

      # Stops reading a stream once its response arrived.
      class StreamAbort < StandardError; end

      # More than `max_message_bytes` without a complete message.
      class MessageTooLargeError < StandardError; end

      attr_reader :url, :session_id, :protocol_version, :server_info

      # `headers` (a Hash) go out with every request; `read_timeout` and
      # `open_timeout` (seconds) are net/http's, nil leaving its defaults.
      def initialize(url:, headers: {}, max_message_bytes: MAX_MESSAGE_BYTES, read_timeout: nil, open_timeout: nil)
        unless max_message_bytes.is_a?(Integer) && max_message_bytes > 0
          raise ArgumentError, "max_message_bytes must be a positive Integer"
        end

        @url = url
        @uri = URI.parse(url)
        @header_names = []
        @header_values = []
        headers.each do |name, value|
          @header_names << name.to_s
          @header_values << value.to_s
        end
        @max_message_bytes = max_message_bytes
        @read_timeout = read_timeout
        @open_timeout = open_timeout
        @session_id = nil
        @protocol_version = nil
        @server_info = nil
        @connected = false
      end

      # The `initialize` handshake: the InitializeResult (a Hash). Already
      # connected, the cached result, with no request.
      def connect(client_info: nil, protocol_version: nil, capabilities: {})
        return J.obj(@server_info) if @connected

        request = Wire.initialize_request(client_info, protocol_version, capabilities)
        response = send_request(request: request)
        result = J.empty_hash
        begin
          result = Wire.initialize_result(J.obj(response))
        rescue RequestHandlerError => e
          clear_session
          raise e
        end

        begin
          send_request(request: Wire.initialized_notification)
        rescue StandardError => e
          clear_session
          raise e
        end

        @server_info = result
        @connected = true
        result
      end

      # Whether `connect` completed the handshake (false again after
      # `close` or an expired session).
      def connected?
        @connected
      end

      # Sends a request (or, as `connect` does for `notifications/initialized`,
      # a notification) and returns the parsed response: a Hash, or nil for a
      # 202 Accepted, an empty JSON body or a notification's stream.
      def send_request(request:)
        request_id = request["id"]
        method = J.str(request["method"])
        params = request["params"]
        info = Wire.request_info(method, params)
        begin
          exchange = Exchange.new(->(message) { answer_server_request(message) }, request_id, @max_message_bytes, true)
          names = session_header_names
          values = session_header_values
          add_metadata_headers(names, values, method, params)
          perform("POST", JSON.generate(request), names, values, exchange)
          raise StatusError.new(exchange.status) if exchange.status >= 400

          body = resolve_response_body(exchange, request_id, info)
          reject_invalid_response!(body, info) unless request_id.nil?
          capture_session_info(method, exchange, body)
          body
        rescue RequestHandlerError => e
          raise e
        rescue MessageTooLargeError => e
          raise RequestHandlerError.new(e.message, info, error_type: :internal_error)
        rescue StatusError => e
          raise status_error(e, method, info)
        rescue StandardError => e
          raise RequestHandlerError.new("Internal error handling " + method + " request", info,
                                        error_type: :internal_error, original_error: e)
        end
      end

      # Sends a notification; the answer's body is not read. Returns nil.
      def send_notification(notification:)
        method = J.str(notification["method"])
        begin
          exchange = Exchange.new(IGNORE_REQUEST, J.null, @max_message_bytes, false)
          perform("POST", JSON.generate(notification), session_header_names, session_header_values, exchange)
          raise StatusError.new(exchange.status) if exchange.status >= 400
        rescue MessageTooLargeError => e
          raise RequestHandlerError.new(e.message, Wire.method_info(method), error_type: :internal_error)
        rescue StandardError => e
          raise RequestHandlerError.new("Failed to send " + method + " notification", Wire.method_info(method),
                                        error_type: :internal_error, original_error: e)
        end
        nil
      end

      # Ends the session: a DELETE with the session id (404 and 405 count as
      # done), then the session state is cleared whatever happened. Without a
      # session it only clears. Returns nil.
      def close
        if @session_id.nil?
          clear_session
          return nil
        end

        begin
          exchange = Exchange.new(IGNORE_REQUEST, J.null, @max_message_bytes, false)
          perform("DELETE", nil, session_header_names, session_header_values, exchange)
          status = exchange.status
          raise StatusError.new(status) if status >= 400 && status != 404 && status != 405
        rescue MessageTooLargeError => e
          raise RequestHandlerError.new(e.message, J.empty_hash, error_type: :internal_error)
        rescue StandardError => e
          raise RequestHandlerError.new("Internal error handling DELETE request", J.empty_hash,
                                        error_type: :internal_error, original_error: e)
        ensure
          clear_session
        end
        nil
      end

      # What `inspect` shows, as ruby-sdk: the header names only (their
      # values are often credentials), the URL without userinfo and query,
      # and whether a session is open.
      def inspect
        safe = @uri.scheme.to_s.downcase + "://" + @uri.host.to_s.downcase
        safe += ":" + @uri.port.to_s unless @uri.port == @uri.default_port
        safe += @uri.path.to_s unless @uri.path.to_s == "/"
        "#<" + self.class.name.to_s + " url=" + safe.inspect + " headers=" + @header_names.inspect +
          " session_id=" + (@session_id.nil? ? "nil" : "[present]") + " oauth=nil>"
      end

      private

      # Answers a server request read from a stream, as ruby-sdk does with no
      # handler registered: a `ping` with a String or numeric id gets the
      # empty result, anything else -32601. An error status raises
      # StatusError, which fails the request whose stream carried it.
      def answer_server_request(message)
        id = message["id"]
        # ruby-sdk's test: a String or a Numeric (the unwritable ones were
        # dropped before this is called).
        string_or_number = case id
                           when String then true
                           when Integer then true
                           when Float then true
                           else false
                           end
        answer = message["method"] == "ping" && string_or_number ? Wire.pong(message) : Wire.method_not_found(message)
        exchange = Exchange.new(IGNORE_REQUEST, J.null, @max_message_bytes, false)
        perform("POST", JSON.generate(answer), session_header_names, session_header_values, exchange)
        raise StatusError.new(exchange.status) if exchange.status >= 400

        nil
      end

      # One HTTP exchange on a connection of its own. Headers go out in
      # Faraday's order: Accept, the user's headers, then Accept-Encoding:
      # identity, Content-Type for a body, then `names`/`values` (later ones
      # win, names compare case-blind).
      def perform(verb, body, names, values, exchange)
        http = Net::HTTP.new(@uri.host, @uri.port)
        http.use_ssl = true if @uri.scheme == "https"
        http.read_timeout = @read_timeout unless @read_timeout.nil?
        http.open_timeout = @open_timeout unless @open_timeout.nil?
        path = @uri.request_uri
        req = verb == "DELETE" ? Net::HTTP::Delete.new(path) : Net::HTTP::Post.new(path)
        req["Accept"] = ACCEPT_HEADER
        i = 0
        while i < @header_names.length
          req[@header_names[i]] = @header_values[i]
          i += 1
        end
        # No compression, whatever `headers:` say: net/http inflates a
        # compressed body whole before yielding it (Spinel's does), so an SSE
        # stream would not be read as it arrives and the size limits would
        # see only the inflated result.
        req["Accept-Encoding"] = "identity"
        unless body.nil?
          req["Content-Type"] = "application/json" if req["Content-Type"].nil?
          req.body = body
        end
        i = 0
        while i < names.length
          req[names[i]] = values[i]
          i += 1
        end
        begin
          http.start do |h|
            h.request(req) do |res|
              exchange.start(res.code.to_i, res["content-type"], res[SESSION_ID_HEADER])
              res.read_body { |chunk| exchange.feed(chunk) }
            end
          end
        rescue StreamAbort
          nil
        end
        nil
      end

      def session_header_names
        names = []
        names << SESSION_ID_HEADER unless @session_id.nil?
        names << PROTOCOL_VERSION_HEADER unless @protocol_version.nil?
        names
      end

      def session_header_values
        values = []
        values << @session_id.to_s unless @session_id.nil?
        values << @protocol_version.to_s unless @protocol_version.nil?
        values
      end

      # SEP-2243 request metadata: `Mcp-Method`, and `Mcp-Name` from
      # `params.name` (or `params.uri`; only the uri for resources/read)
      # when that is a String.
      def add_metadata_headers(names, values, method, params)
        names << METHOD_HEADER
        values << method
        return unless J.shape(params) == "object"

        p = J.obj(params)
        name = method == "resources/read" ? J.null : p["name"]
        name = p["uri"] unless J.shape(name) == "string"
        return unless J.shape(name) == "string"

        names << NAME_HEADER
        values << encode_header_value(J.str(name))
      end

      # A value that is not printable ASCII without edge whitespace (or that
      # looks encoded already) goes out as `=?base64?<base64>?=`.
      def encode_header_value(value)
        return value if safe_header_value?(value)

        "=?base64?" + [value].pack("m0") + "?="
      end

      def safe_header_value?(value)
        return false unless value.bytes.all? { |b| b >= 0x20 && b <= 0x7e }
        return false if value.start_with?("=?base64?") && value.end_with?("?=")
        return true if value.empty?

        !value.start_with?(" ") && !value.start_with?("\t") && !value.end_with?(" ") && !value.end_with?("\t")
      end

      # The body of the exchange: the SSE response event, else nil for 202,
      # else the JSON body; a stream without a response or another content
      # type fail a request, and acknowledge a notification on a 2xx status.
      def resolve_response_body(exchange, request_id, info)
        return exchange.response if exchange.responded?
        return J.null if exchange.status == 202

        success = exchange.status >= 200 && exchange.status < 300
        if exchange.event_stream?
          return J.null if request_id.nil? && success

          raise RequestHandlerError.new("No valid JSON-RPC response found in SSE stream", info, error_type: :parse_error)
        end

        if exchange.json?
          buffer = exchange.buffer
          return J.null if buffer.empty?

          begin
            return JSON.parse(buffer)
          rescue JSON::ParserError => e
            raise RequestHandlerError.new("Failed to parse JSON response: " + e.message, info, error_type: :parse_error)
          end
        end

        return J.null if request_id.nil? && success

        raise RequestHandlerError.new(
          "Unsupported Content-Type: " + exchange.content_type_inspect +
            ". Expected application/json or text/event-stream.",
          info, error_type: :unsupported_media_type
        )
      end

      # A response must be a JSON object whose `jsonrpc` is "2.0"; no body
      # at all passes.
      def reject_invalid_response!(body, info)
        return if body.nil?
        return if J.shape(body) == "object" && J.obj(body)["jsonrpc"] == Wire::JSONRPC

        raise RequestHandlerError.new('Server response is not a valid JSON-RPC 2.0 message: "jsonrpc" must be "2.0"',
                                      info, error_type: :parse_error)
      end

      # From the answer to `initialize` only: the session id (when the
      # server gave a non-empty one) and the protocol version, each kept once.
      def capture_session_info(method, exchange, body)
        return unless method == "initialize"

        sid = exchange.session_id_header
        @session_id = sid if @session_id.nil? && !sid.empty?
        return unless @protocol_version.nil?

        version = J.obj(J.obj(body)["result"])["protocolVersion"]
        @protocol_version = J.str(version) if J.shape(version) == "string"
      end

      def clear_session
        @session_id = nil
        @protocol_version = nil
        @server_info = nil
        @connected = false
      end

      def status_error(error, method, info)
        case error.status
        when 400
          RequestHandlerError.new("The " + method + " request is invalid", info,
                                  error_type: :bad_request, original_error: error)
        when 401
          RequestHandlerError.new("You are unauthorized to make " + method + " requests", info,
                                  error_type: :unauthorized, original_error: error)
        when 403
          RequestHandlerError.new("You are forbidden to make " + method + " requests", info,
                                  error_type: :forbidden, original_error: error)
        when 404
          if @session_id.nil?
            RequestHandlerError.new("The " + method + " request is not found", info,
                                    error_type: :not_found, original_error: error)
          else
            clear_session
            SessionExpiredError.new("The " + method + " request is not found", info, original_error: error)
          end
        when 422
          RequestHandlerError.new("The " + method + " request is unprocessable", info,
                                  error_type: :unprocessable_entity, original_error: error)
        else
          RequestHandlerError.new("Internal error handling " + method + " request", info,
                                  error_type: :internal_error, original_error: error)
        end
      end

      # What one exchange read: its status and headers, and either the SSE
      # response event (answering server requests met on the way) or the
      # buffered body. A discarding exchange only counts the bytes.
      class Exchange
        attr_reader :status, :buffer, :response, :session_id_header

        # `on_request` is called with each server request the stream carries.
        def initialize(on_request, request_id, max_message_bytes, reading)
          @on_request = on_request
          @request_id = request_id
          @max_message_bytes = max_message_bytes
          @reading = reading
          @status = 0
          @content_type = String.new
          @has_content_type = false
          @session_id_header = String.new
          @buffer = String.new
          @received = 0
          @parser = SSEParser.new
          @response = J.null
          @responded = false
        end

        def start(status, content_type, session_id)
          @status = status
          unless content_type.nil?
            @content_type = content_type.to_s
            @has_content_type = true
          end
          @session_id_header = session_id.to_s unless session_id.nil?
        end

        def responded?
          @responded
        end

        def event_stream?
          media_type?("text/event-stream")
        end

        def json?
          media_type?("application/json")
        end

        def content_type_inspect
          @has_content_type ? @content_type.inspect : "nil"
        end

        def feed(chunk)
          unless @reading
            @received += chunk.bytesize
            if @received > @max_message_bytes
              raise MessageTooLargeError, "Server response body exceeds " + @max_message_bytes.to_s + " bytes"
            end

            return
          end

          if event_stream?
            @parser.feed(chunk).each { |data| event(data) }
            raise StreamAbort if @responded && @status < 400

            if @parser.buffered_bytes > @max_message_bytes
              raise MessageTooLargeError,
                    "Server SSE event exceeds " + @max_message_bytes.to_s + " bytes without completing"
            end
          else
            @buffer << chunk.b
            if @buffer.bytesize > @max_message_bytes
              raise MessageTooLargeError, "Server response body exceeds " + @max_message_bytes.to_s + " bytes"
            end
          end
        end

        private

        # The content type is `type`, case-blind, after spaces or tabs and
        # before `;` or the end (ruby-sdk's regexps).
        def media_type?(type)
          return false unless @has_content_type

          s = @content_type.downcase
          i = 0
          i += 1 while i < s.length && (s[i] == " " || s[i] == "\t")
          return false unless s[i, type.length] == type

          i += type.length
          i += 1 while i < s.length && (s[i] == " " || s[i] == "\t")
          i == s.length || s[i] == ";"
        end

        def event(data)
          return if data.empty?

          parsed = J.null
          begin
            parsed = JSON.parse(data)
          rescue JSON::ParserError
            return
          end
          return unless J.shape(parsed) == "object"

          message = J.obj(parsed)
          if message.key?("result") || message.key?("error")
            # A response carrying another request's id does not answer this
            # one; one carrying no id does (a server refusing an unreadable id).
            id = message["id"]
            return if !@request_id.nil? && !id.nil? && id != @request_id
            return if @responded

            @response = message
            @responded = true
          elsif server_request?(message) && !unwritable_id?(message["id"])
            @on_request.call(message)
          end
        end

        def server_request?(message)
          method = message["method"]
          !method.nil? && method != false && message.key?("id") && message["jsonrpc"] == Wire::JSONRPC
        end

        # An id the answer could not carry: an Integer over 128 bits or a
        # non-finite Float.
        def unwritable_id?(id)
          case id
          when Integer then id.bit_length > Wire::MAX_INTEGER_ID_BITS
          when Float then !id.to_f.finite?
          else false
          end
        end
      end
      private_constant :Exchange
    end
  end
end
