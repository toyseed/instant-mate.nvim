local M = {}

---@class InstantMateUIConfig
---@field layout "right_split"
---@field width number
---@field min_width integer
---@field input_height integer
---@field max_input_height integer
---@field show_tool_events boolean
---@field output_number boolean

---@class InstantMateContextConfig
---@field always_include_filepath boolean
---@field include_selection boolean
---@field around_cursor_lines integer
---@field include_diagnostics boolean
---@field track_cursor boolean

---@class InstantMateAgentConfig
---@field cmd string
---@field model? string
---@field effort? string
---@field models? (string|table)[]
---@field extra_args? string[]
---@field allowed_tools? string[]
---@field sandbox? string

---@class InstantMateKeymapsConfig
---@field toggle string|false
---@field select_agent string|false
---@field select_model string|false
---@field close string|false

---@class InstantMateConfig
---@field default_agent string
---@field agent_priority string[]
---@field permission_mode "readonly"|"edit"
---@field persist_selection boolean
---@field state_file? string
---@field ui InstantMateUIConfig
---@field context InstantMateContextConfig
---@field agents table<string, InstantMateAgentConfig>
---@field keymaps InstantMateKeymapsConfig

---@type InstantMateConfig
M.defaults = {
  default_agent = "auto",
  agent_priority = { "antigravity", "claude", "codex" },
  permission_mode = "readonly",
  persist_selection = true,
  state_file = nil,

  ui = {
    layout = "right_split",
    width = 0.33,
    min_width = 48,
    input_height = 4,
    max_input_height = 10,
    show_tool_events = true,
    output_number = true,
  },

  context = {
    always_include_filepath = true,
    include_selection = true,
    around_cursor_lines = 20,
    include_diagnostics = true,
    track_cursor = true,
  },

  agents = {
    antigravity = { cmd = "agy", model = nil, effort = nil, models = nil, extra_args = {} },
    claude = { cmd = "claude", model = nil, effort = nil, models = nil, allowed_tools = { "Read", "Grep", "Glob" }, extra_args = {} },
    codex = { cmd = "codex", model = nil, effort = nil, models = nil, sandbox = "read-only", extra_args = {} },
  },

  keymaps = {
    toggle = "<leader>im",
    select_agent = "<leader>iM",
    select_model = false,
    close = "<leader>iq",
  },
}

---@type InstantMateConfig
local current = vim.deepcopy(M.defaults)

---@param cfg InstantMateConfig
---@return boolean, string?
function M.validate(cfg)
  if type(cfg.default_agent) ~= "string" or cfg.default_agent == "" then
    return false, "default_agent must be a non-empty string"
  end

  if type(cfg.agent_priority) ~= "table" or #cfg.agent_priority == 0 then
    return false, "agent_priority must be a non-empty list of agent names"
  end

  if cfg.permission_mode ~= "readonly" and cfg.permission_mode ~= "edit" then
    return false, "permission_mode must be 'readonly' or 'edit'"
  end

  if type(cfg.ui) ~= "table" then
    return false, "ui must be a table"
  end
  if cfg.ui.layout ~= "right_split" then
    return false, "ui.layout only supports 'right_split' in v1"
  end
  if type(cfg.ui.width) ~= "number" or cfg.ui.width <= 0 then
    return false, "ui.width must be a positive number"
  end
  if type(cfg.ui.min_width) ~= "number" or cfg.ui.min_width < 10 then
    return false, "ui.min_width must be >= 10"
  end
  if type(cfg.ui.input_height) ~= "number" or cfg.ui.input_height < 1 then
    return false, "ui.input_height must be >= 1"
  end
  if type(cfg.ui.max_input_height) ~= "number" or cfg.ui.max_input_height < cfg.ui.input_height then
    return false, "ui.max_input_height must be >= ui.input_height"
  end
  if type(cfg.ui.output_number) ~= "boolean" then
    return false, "ui.output_number must be a boolean"
  end

  if type(cfg.context) ~= "table" then
    return false, "context must be a table"
  end
  if type(cfg.context.around_cursor_lines) ~= "number" or cfg.context.around_cursor_lines < 0 then
    return false, "context.around_cursor_lines must be >= 0"
  end

  if type(cfg.agents) ~= "table" then
    return false, "agents must be a table"
  end

  if type(cfg.persist_selection) ~= "boolean" then
    return false, "persist_selection must be a boolean"
  end
  if cfg.state_file ~= nil and (type(cfg.state_file) ~= "string" or cfg.state_file == "") then
    return false, "state_file must be a non-empty string or nil"
  end

  return true, nil
end

---@param opts? table
---@return InstantMateConfig
function M.setup(opts)
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  local ok, err = M.validate(merged)
  if not ok then
    error("instant-mate.nvim invalid config: " .. tostring(err))
  end
  current = merged
  return current
end

---@return InstantMateConfig
function M.get()
  return current
end

---@return InstantMateConfig
function M.reset()
  current = vim.deepcopy(M.defaults)
  return current
end

return M
