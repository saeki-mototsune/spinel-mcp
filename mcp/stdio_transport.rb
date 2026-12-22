require_relative "server_session"

module MCP
  class Server
    module Transports
      # Newline-delimited JSON-RPC over two streams, as ruby-sdk's stdio
      # transport: one message per line in, one answer per line out.
      class StdioTransport
        # Longest line read, newline included, as ruby-sdk: without a limit a
        # peer that never sends a newline grows one String until memory ends.
        MAX_LINE_BYTES = 4 * 1024 * 1024

        def initialize(server, input: $stdin, output: $stdout, max_line_bytes: MAX_LINE_BYTES)
          # A nil or negative limit would make #gets read without a bound.
          unless max_line_bytes.is_a?(Integer) && max_line_bytes > 0
            raise ArgumentError, "max_line_bytes must be a positive Integer"
          end

          @max_line_bytes = max_line_bytes
          @server = server
          @input = input
          @output = output
          @open = false
        end

        # Serves until the input ends or #close is called, on one
        # MCP::ServerSession (so a second `initialize` is refused). Every
        # line is answered, a blank one with Parse error as ruby-sdk; an
        # empty answer (a notification) writes nothing.
        #
        # A line that reaches max_line_bytes before its newline ends the loop
        # unanswered, as ruby-sdk: the rest of it is not read. Ctrl-C ends the
        # loop too, without a backtrace.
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
            line = @input.gets("\n", @max_line_bytes)
            break if line.nil?
            break if !line.end_with?("\n") && line.bytesize >= @max_line_bytes

            answer = session.handle_json(strip_frame(line))
            next if answer.empty?

            @output.write(answer + "\n")
            @output.flush
          end
          nil
        rescue Interrupt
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
