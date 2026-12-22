require_relative "../j"

module MCP
  class Tool
    class Annotations
      attr_reader :title, :read_only_hint, :destructive_hint, :idempotent_hint, :open_world_hint

      # Defaults as ruby-sdk.
      def initialize(title: nil, read_only_hint: false, destructive_hint: true, idempotent_hint: false, open_world_hint: true)
        @title = title
        @read_only_hint = read_only_hint
        @destructive_hint = destructive_hint
        @idempotent_hint = idempotent_hint
        @open_world_hint = open_world_hint
      end

      # For the DSL and `define`, where a hint not given arrives as nil and
      # takes its default.
      def self.mcp_build(title, read_only_hint, destructive_hint, idempotent_hint, open_world_hint)
        new(
          title: title,
          read_only_hint: read_only_hint.nil? ? false : read_only_hint,
          destructive_hint: destructive_hint.nil? ? true : destructive_hint,
          idempotent_hint: idempotent_hint.nil? ? false : idempotent_hint,
          open_world_hint: open_world_hint.nil? ? true : open_world_hint
        )
      end

      # The wire form, keys in ruby-sdk's order; nil ones are left out.
      def mcp_h
        h = J.empty_hash
        h["destructiveHint"] = @destructive_hint unless @destructive_hint.nil?
        h["idempotentHint"] = @idempotent_hint unless @idempotent_hint.nil?
        h["openWorldHint"] = @open_world_hint unless @open_world_hint.nil?
        h["readOnlyHint"] = @read_only_hint unless @read_only_hint.nil?
        h["title"] = @title unless @title.nil?
        h
      end

      def to_h
        mcp_h
      end
    end
  end
end
