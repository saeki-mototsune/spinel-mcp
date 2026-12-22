module MCP
  class Client
    class HTTP
      # An incremental parser for a `text/event-stream` body, as the
      # event_stream_parser gem ruby-sdk uses: lines end with CRLF, LF or CR
      # (a CR at the end of one chunk and an LF at the start of the next are
      # one line end), a blank line dispatches the event, `:` starts a
      # comment, the value of `field: value` loses one leading whitespace
      # character, and the `data` lines of an event are joined with "\n". An
      # event without data is not dispatched. The `event`, `id` and `retry`
      # fields are read and kept, but the transport does not resume a stream,
      # so only the data matters to it.
      class SSEParser
        def initialize
          @buffer = String.new
          @data = String.new
          @event_type = String.new
          @last_event_id = String.new
          @pending_cr = false
        end

        # Feeds a chunk of the body and returns the data of every event it
        # completed, in order. Only the new bytes are searched for line ends:
        # what was held before has none.
        def feed(chunk)
          events = []
          text = chunk.b
          if @pending_cr && text.bytesize > 0
            @pending_cr = false
            text = text.byteslice(1, text.bytesize - 1).to_s if text.byteslice(0, 1) == "\n"
          end
          from = @buffer.bytesize
          @buffer << text
          size = @buffer.bytesize
          start = 0
          # The next LF and CR at or after `from` (`size` when none), each
          # searched for again only once `from` has passed it, so a chunk
          # costs one pass over its bytes.
          lf = -1
          cr = -1
          loop do
            lf = next_at("\n", from, size) if lf < from
            cr = next_at("\r", from, size) if cr < from
            pos = lf < cr ? lf : cr
            break if pos >= size

            stop = pos + 1
            if @buffer.byteslice(pos, 1) == "\r"
              if stop == size
                @pending_cr = true
              elsif @buffer.byteslice(stop, 1) == "\n"
                stop += 1
              end
            end
            data = process_line(@buffer.byteslice(start, pos - start).to_s)
            events << data unless data.nil?
            start = stop
            from = stop
          end
          @buffer = @buffer.byteslice(start, size - start).to_s if start > 0
          events
        end

        # The bytes held for an event not yet dispatched: the partial line and
        # the event's buffered fields (ruby-sdk's `parser_buffered_bytes`).
        def buffered_bytes
          @buffer.bytesize + @data.bytesize + @event_type.bytesize + @last_event_id.bytesize
        end

        private

        # The offset of the first `byte` in @buffer at or after `from`, or
        # `size` when there is none.
        def next_at(byte, from, size)
          return size if from >= size

          i = @buffer.index(byte, from)
          i.nil? ? size : i
        end

        # The data of the event a blank line dispatches, else nil.
        def process_line(line)
          return dispatch if line.empty?
          return nil if line.byteslice(0, 1) == ":"

          colon = line.index(":")
          if colon.nil?
            process_field(line, String.new)
          else
            value = line.byteslice(colon + 1, line.bytesize - colon - 1).to_s
            first = value.byteslice(0, 1)
            if first == " " || first == "\t" || first == "\f" || first == "\v"
              value = value.byteslice(1, value.bytesize - 1).to_s
            end
            process_field(line.byteslice(0, colon).to_s, value)
          end
          nil
        end

        def process_field(field, value)
          case field
          when "event" then @event_type = value
          when "data"
            @data << value
            @data << "\n"
          when "id"
            @last_event_id = value unless value.include?("\0")
          end
        end

        def dispatch
          if @data.empty?
            @event_type = String.new
            return nil
          end

          data = @data.byteslice(0, @data.bytesize - 1).to_s
          @data = String.new
          @event_type = String.new
          data
        end
      end
    end
  end
end
