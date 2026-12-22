module MCP
  module StringUtils
    # "MyApp::HTTPGetTool" -> "http_get_tool", as ruby-sdk.
    def self.handle_from_class_name(class_name)
      last = class_name.split("::").last
      (last || class_name)
        .gsub(/(?<=[A-Z])(?=[A-Z][a-z])/, "_")
        .gsub(/(?<=[a-z\d])(?=[A-Z])/, "_")
        .tr("-", "_")
        .downcase
    end
  end
end
