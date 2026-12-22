module MCP
  # One client connection to a server, as ruby-sdk's ServerSession: the
  # state the protocol keeps per connection (whether `initialize` was
  # answered), apart from the server, which keeps none. The stdio transport
  # makes one per `open`; an HTTP layer can keep one per MCP session.
  class ServerSession
    attr_reader :server

    def initialize(server:)
      @server = server
      @initialized = false
    end

    # Answers one message on this connection: Server#handle_json, which
    # refuses a second `initialize` here.
    def handle_json(text)
      @server.handle_json(text, self)
    end

    def initialized?
      @initialized
    end

    # Called by the server once `initialize` is answered.
    def mcp_mark_initialized
      @initialized = true
      nil
    end
  end
end
