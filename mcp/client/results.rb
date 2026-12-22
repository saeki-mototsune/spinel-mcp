module MCP
  class Client
    # Result objects returned by `list_tools`, `list_prompts`, `list_resources`
    # and `list_resource_templates`, as ruby-sdk: the page items, the opaque
    # `next_cursor` (nil on the last page), `meta` (the result's `_meta`) and
    # the `ttl_ms` / `cache_scope` cache hints (`ttlMs` / `cacheScope`).
    # Every member but the items is the parsed value the server sent.
    ListToolsResult = Struct.new(:tools, :next_cursor, :meta, :ttl_ms, :cache_scope, keyword_init: true)
    ListPromptsResult = Struct.new(:prompts, :next_cursor, :meta, :ttl_ms, :cache_scope, keyword_init: true)
    ListResourcesResult = Struct.new(:resources, :next_cursor, :meta, :ttl_ms, :cache_scope, keyword_init: true)
    ListResourceTemplatesResult = Struct.new(:resource_templates, :next_cursor, :meta, :ttl_ms, :cache_scope,
                                             keyword_init: true)
  end
end
