require_relative "server_session"

module MCP
  class Server
    module Transports
      # Newline-delimited JSON-RPC over two streams, as ruby-sdk's stdio
      # transport: one message per line in, one answer per line out.
      class StdioTransport
        def initialize(server, input: $stdin, output: $stdout)
          @server = server
          @input = input
          @output = output
          @open = false
        end

        # Serves until the input ends or #close is called, on one
        # MCP::ServerSession (so a second `initialize` is refused). Every
        # line is answered, a blank one with Parse error as ruby-sdk; an
        # empty answer (a notification) writes nothing.
        def open
          @open = true
          session = ServerSession.new(server: @server)
          # A C locale would otherwise read and write US-ASCII under CRuby.
          # Only the process's own streams are set: an injected stream keeps
          # its encoding. STDIN/STDOUT, not $stdin/$stdout: under Spinel
          # set_encoding on a slot that holds a File or a StringIO does not
          # compile, and a program may put a StringIO in $stdout.
          STDIN.set_encoding("UTF-8") if @input.equal?(STDIN)
          STDOUT.set_encoding("UTF-8") if @output.equal?(STDOUT)
          while @open
            line = @input.gets
            break if line.nil?

            answer = session.handle_json(strip_frame(line))
            next if answer.empty?

            @output.write(answer + "\n")
            @output.flush
          end
          nil
        end

        # Makes #open return once the current line is answered.
        def close
          @open = false
          nil
        end

        private

        # Strips as bytes, as ruby-sdk: String#strip raises on invalid UTF-8,
        # which would end the loop instead of letting the server answer.
        def strip_frame(line)
          line.b.strip.force_encoding(Encoding::UTF_8)
        end
      end
    end
  end
end
