require "json"
require_relative "../j"
require_relative "wire"

module MCP
  class Client
    # ruby-sdk 1.14.0's MCP::Client::Stdio for the legacy lifecycle: it spawns
    # the server as a child process and exchanges one JSON-RPC message per line
    # over its stdin and stdout; its stderr is discarded. Open3 and IO.popen
    # are not in every Spinel, so it uses Process.spawn and two IO.pipes.
    #
    # Requests from several threads are sent one at a time.
    class Stdio
      # Seconds to wait for the server process to exit before sending SIGTERM,
      # and again before SIGKILL.
      CLOSE_TIMEOUT = 2
      STDOUT_READ_SIZE = 8192
      # Default upper bound on one frame read from the server's stdout.
      MAX_LINE_BYTES = 4 * 1024 * 1024
      # How often a waiting read looks whether `close` was called meanwhile.
      READ_SLICE = 0.1

      WINDOWS_INHERITED_ENV_VARS = [
        "APPDATA", "HOMEDRIVE", "HOMEPATH", "LOCALAPPDATA", "PATH", "PATHEXT", "PROCESSOR_ARCHITECTURE",
        "SYSTEMDRIVE", "SYSTEMROOT", "TEMP", "USERNAME", "USERPROFILE", "GEM_HOME", "GEM_PATH"
      ].freeze
      UNIX_INHERITED_ENV_VARS = ["HOME", "LOGNAME", "PATH", "SHELL", "TERM", "USER", "GEM_HOME", "GEM_PATH"].freeze
      DEFAULT_INHERITED_ENV_VARS =
        RUBY_PLATFORM.include?("mingw") || RUBY_PLATFORM.include?("mswin") ? WINDOWS_INHERITED_ENV_VARS : UNIX_INHERITED_ENV_VARS

      attr_reader :command, :args, :env, :server_info

      def initialize(command:, args: [], env: nil, inherit_env: false, read_timeout: nil, max_line_bytes: MAX_LINE_BYTES)
        unless max_line_bytes.is_a?(Integer) && max_line_bytes > 0
          raise ArgumentError, "max_line_bytes must be a positive Integer"
        end

        unless read_timeout.nil? || (read_timeout.is_a?(Numeric) && read_timeout > 0 && read_timeout.to_f.finite?)
          raise ArgumentError, "read_timeout must be a positive finite number or nil"
        end

        @command = command
        # ruby-sdk's `*@args` takes nil for no arguments.
        @args = args.nil? ? [] : args
        @env = env
        @inherit_env = inherit_env
        # 0.0 stands for "no timeout".
        @read_timeout = read_timeout.nil? ? 0.0 : read_timeout.to_f
        @max_line_bytes = max_line_bytes
        @stdin = nil
        @stdout = nil
        @pid = 0
        @reaped = true
        @started = false
        @initialized = false
        @server_info = nil
        # Bumped by `close`, so that a read waiting in another thread ends.
        @generation = 0
        @read_buffer = String.new(encoding: Encoding::BINARY)
        @write_mutex = Mutex.new
        @exchange_mutex = Mutex.new
      end

      # The default `inspect` would print the values of `env:` and the
      # arguments, where API keys usually go.
      def inspect
        names = []
        @env&.each_key { |key| names << key.to_s }
        "#<MCP::Client::Stdio command=" + @command.inspect + " args=" + @args.length.to_s +
          " env=" + names.inspect + " started=" + @started.to_s + ">"
      end

      # The `initialize` handshake: spawns the server if needed, sends
      # `initialize` and `notifications/initialized`, and returns (and keeps)
      # the InitializeResult. A second call returns it without any I/O.
      def connect(client_info: nil, protocol_version: nil, capabilities: {})
        return @server_info if connected?

        request = Wire.initialize_request(client_info, protocol_version, capabilities)
        start unless @started
        generation = @generation
        result = Wire.initialize_result(exchange(request, generation))
        write(Wire.initialized_notification, J.empty_hash, generation)
        @server_info = result
        @initialized = true
        result
      end

      def connected?
        @initialized
      end

      # The negotiated protocol version, nil before `connect` and after `close`.
      def protocol_version
        info = @server_info
        case info
        when Hash then info["protocolVersion"]
        end
      end

      # Writes `request` and returns the response with its id. A `ping` from
      # the server is answered meanwhile; anything else it sends is skipped.
      def send_request(request:)
        # Read first: a `close` from here on fails this request.
        generation = @generation
        raise "MCP::Client#connect must be called before sending requests." unless connected?

        exchange(request, generation)
      end

      # Writes a notification, connecting first if needed.
      def send_notification(notification:)
        start unless @started
        connect unless connected?
        write(notification, J.empty_hash, @generation)
        nil
      end

      # Spawns the server process.
      def start
        raise "MCP::Client::Stdio already started" if @started

        spawn_env = {}
        DEFAULT_INHERITED_ENV_VARS.each do |key|
          value = ENV[key]
          spawn_env[key] = value unless value.nil?
        end
        @env&.each { |key, value| spawn_env[key] = value }

        child_in = nil
        stdin = nil
        stdout = nil
        child_out = nil
        begin
          reject_nul!(spawn_env)
          child_in, stdin = IO.pipe
          stdout, child_out = IO.pipe
          @pid = Process.spawn(spawn_env, @command, *@args,
                               in: child_in, out: child_out, err: File::NULL, unsetenv_others: !@inherit_env)
        rescue StandardError => e
          close_stream(stdin)
          close_stream(stdout)
          raise RequestHandlerError.new("Failed to spawn server process: " + e.message, J.empty_hash,
                                        original_error: e)
        ensure
          close_stream(child_in)
          close_stream(child_out)
        end
        stdin.sync = true
        # Under the write lock, so that a write that finds this stdin also
        # finds the generation of the `close` before it.
        @write_mutex.synchronize do
          @stdin = stdin
          @stdout = stdout
        end
        @read_buffer = String.new(encoding: Encoding::BINARY)
        @reaped = false
        @started = true
        nil
      end

      # Closes the pipes and waits for the server to exit, sending SIGTERM and
      # then SIGKILL to one that does not.
      def close
        return unless @started

        @started = false
        @initialized = false
        @server_info = nil
        # A write in progress holds the lock and may be blocked on a full
        # pipe, which only closing its stdin ends: wait for the lock only
        # when it is free. A write checks the generation under the lock, and
        # `start` publishes the next stdin under it, so none reaches the
        # next server either way.
        locked = @write_mutex.try_lock
        begin
          @generation += 1
          close_stream(@stdin)
          close_stream(@stdout)
        ensure
          @write_mutex.unlock if locked
        end
        @read_buffer = String.new(encoding: Encoding::BINARY)

        return if exited_within?(CLOSE_TIMEOUT)

        signal("TERM")
        return if exited_within?(CLOSE_TIMEOUT)

        signal("KILL")
        exited_within?(CLOSE_TIMEOUT)
        nil
      end

      private

      # CRuby's spawn refuses a NUL byte; Spinel's would cut the string there.
      def reject_nul!(spawn_env)
        strings = [@command.to_s]
        @args.each { |arg| strings << arg.to_s }
        spawn_env.each do |key, value|
          strings << key.to_s
          strings << value.to_s
        end
        raise ArgumentError, "string contains null byte" if strings.any? { |string| string.include?("\0") }
      end

      def close_stream(stream)
        stream&.close
      rescue IOError, SystemCallError
        nil
      end

      def signal(name)
        Process.kill(name, @pid)
      rescue Errno::ESRCH
        nil
      end

      # Whether the server process still runs; reaps it once it has exited.
      def running?
        return false if @reaped
        return true if Process.waitpid2(@pid, Process::WNOHANG).nil?

        @reaped = true
        false
      rescue Errno::ECHILD
        @reaped = true
        false
      end

      def exited_within?(seconds)
        deadline = monotonic + seconds
        while running?
          return false if monotonic >= deadline

          sleep 0.01
        end
        true
      end

      def monotonic
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def failure(message, request_info)
        RequestHandlerError.new(message, request_info)
      end

      def ensure_running!
        raise failure("Server process has exited", J.empty_hash) unless running?
      end

      # Fails a request made before the latest `close`.
      def ensure_open!(info, generation)
        raise failure("Transport closed while waiting for server response", info) if generation != @generation
      end

      # `generation` is the caller's: nothing is written after a `close` that
      # followed it, not even to the server of a later `connect`.
      def write(message, info, generation)
        @write_mutex.synchronize do
          ensure_open!(info, generation)
          ensure_running!
          line = JSON.generate(message) + "\n"
          begin
            @stdin.write(line)
            @stdin.flush
          rescue IOError, Errno::EPIPE => e
            raise RequestHandlerError.new("Failed to write to server process", J.empty_hash, original_error: e)
          end
        end
        nil
      end

      # Writes a request and reads frames until the one that answers it.
      # `generation` is the caller's, from before it waits for its turn: a
      # request queued when `close` runs is never written, not even to the
      # server of a later `connect`.
      def exchange(request, generation)
        info = Wire.request_info(request["method"], request["params"])
        @exchange_mutex.synchronize do
          ensure_open!(info, generation)
          write(request, info, generation)
          deadline = @read_timeout > 0.0 ? monotonic + @read_timeout : 0.0
          response = J.null
          loop do
            # `close` makes the server exit, which must not be reported as
            # the server's own doing: look again after each such finding.
            ensure_open!(info, generation)
            unless running?
              ensure_open!(info, generation)
              raise failure("Server process has exited", J.empty_hash)
            end
            line = read_line(info, deadline, generation)
            if line.empty?
              ensure_open!(info, generation)
              raise failure("Server process closed stdout unexpectedly", info)
            end

            frame = parse_frame(line, info)
            if Wire.server_request?(frame)
              answer_ping(frame, generation)
            elsif J.shape(frame) == "object" && Wire.answers?(frame, request)
              response = frame
              break
            end
          end

          # Skipping it instead would wait forever without a `read_timeout`.
          unless J.obj(response)["jsonrpc"] == Wire::JSONRPC
            raise failure('Server response is not a valid JSON-RPC 2.0 message: "jsonrpc" must be "2.0"', info)
          end

          J.obj(response)
        end
      end

      # The frame is stripped as bytes: `String#strip` can raise on invalid
      # UTF-8, and the parser should be what refuses it.
      def parse_frame(line, info)
        JSON.parse(line.b.strip.force_encoding(Encoding::UTF_8))
      rescue JSON::ParserError => e
        raise RequestHandlerError.new("Failed to parse server response", info, original_error: e)
      end

      # Any other server request is left unanswered, as ruby-sdk's stdio.
      def answer_ping(frame, generation)
        write(Wire.pong(frame), J.empty_hash, generation) if Wire.answerable_ping?(frame)
      rescue RequestHandlerError
        # Best effort: not an error of the request whose response is awaited.
      end

      # One newline-terminated frame (or the last bytes before EOF), "" at EOF.
      # Read-ahead and an unfinished frame stay buffered across calls, so that
      # a request after a timeout can finish and skip the late response.
      def read_line(info, deadline, generation)
        offset = 0
        loop do
          ensure_open!(info, generation)

          wait = READ_SLICE
          if deadline > 0.0
            remaining = deadline - monotonic
            raise failure("Timed out waiting for server response", info) unless remaining > 0.0

            wait = remaining if remaining < wait
          end

          newline = @read_buffer.index("\n", offset)
          return @read_buffer.slice!(0, newline + 1) unless newline.nil?

          offset = @read_buffer.bytesize
          break if offset >= @max_line_bytes

          begin
            next if IO.select([@stdout], nil, nil, wait).nil?

            room = @max_line_bytes - offset
            @read_buffer << @stdout.readpartial(room < STDOUT_READ_SIZE ? room : STDOUT_READ_SIZE)
          rescue EOFError
            return offset == 0 ? String.new : @read_buffer.slice!(0, offset)
          rescue IOError
            raise failure("Transport closed while waiting for server response", info)
          end
        end

        # The rest of the oversized frame is still in the pipe, so the stream
        # cannot be resumed.
        close
        raise failure("Server response frame exceeds " + @max_line_bytes.to_s + " bytes without a newline", info)
      end
    end
  end
end
