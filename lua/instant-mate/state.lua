local uv = vim.uv or vim.loop

local M = {}

local STATE_VERSION = 1

---@class InstantMateAgentSelection
---@field model? string
---@field effort? string

---@class InstantMatePersistedState
---@field version integer
---@field selected_agent? string
---@field agents table<string, InstantMateAgentSelection>

---@param cfg? InstantMateConfig
---@return string
function M.get_state_path(cfg)
  if cfg and type(cfg.state_file) == "string" and cfg.state_file ~= "" then
    return cfg.state_file
  end
  return vim.fn.stdpath("state") .. "/instant-mate/state.json"
end

---@return InstantMatePersistedState
local function empty_state()
  return {
    version = STATE_VERSION,
    selected_agent = nil,
    agents = {},
  }
end

---@param val any
---@return string?
local function clean_str(val)
  if type(val) == "string" and val ~= "" then
    return val
  end
  return nil
end

---@param cfg? InstantMateConfig
---@return InstantMatePersistedState
function M.load(cfg)
  if cfg and cfg.persist_selection == false then
    return empty_state()
  end

  local path = M.get_state_path(cfg)
  local ok_read, lines = pcall(vim.fn.readfile, path)
  if not ok_read or type(lines) ~= "table" or #lines == 0 then
    return empty_state()
  end

  local raw = table.concat(lines, "\n")
  if raw == "" then
    return empty_state()
  end

  local ok_dec, decoded = pcall(vim.json.decode, raw)
  if not ok_dec or type(decoded) ~= "table" then
    return empty_state()
  end

  local state = empty_state()
  state.selected_agent = clean_str(decoded.selected_agent)
  if type(decoded.agents) == "table" then
    for agent_name, entry in pairs(decoded.agents) do
      if type(agent_name) == "string" and type(entry) == "table" then
        local model = clean_str(entry.model)
        local effort = clean_str(entry.effort)
        if model or effort then
          state.agents[agent_name] = {
            model = model,
            effort = effort,
          }
        end
      end
    end
  end

  return state
end

---@param state InstantMatePersistedState
---@param cfg? InstantMateConfig
---@return boolean, string?
function M.save(state, cfg)
  if cfg and cfg.persist_selection == false then
    return true, nil
  end

  local path = M.get_state_path(cfg)
  local dir = vim.fs.dirname(path)
  if dir and dir ~= "" then
    local ok_dir = pcall(vim.fn.mkdir, dir, "p")
    if not ok_dir then
      return false, "Failed to create state directory: " .. dir
    end
  end

  local payload = {
    version = STATE_VERSION,
    selected_agent = type(state) == "table" and clean_str(state.selected_agent) or nil,
    agents = {},
  }
  if type(state) == "table" and type(state.agents) == "table" then
    for agent_name, entry in pairs(state.agents) do
      if type(agent_name) == "string" and type(entry) == "table" then
        local model = clean_str(entry.model)
        local effort = clean_str(entry.effort)
        if model or effort then
          payload.agents[agent_name] = {
            model = model,
            effort = effort,
          }
        end
      end
    end
  end

  local ok_enc, encoded = pcall(vim.json.encode, payload)
  if not ok_enc or type(encoded) ~= "string" then
    return false, "Failed to encode state JSON"
  end

  -- Atomic write: write temp file in same directory, then fs_rename into place.
  local tmp_path = string.format("%s.tmp.%d.%d", path, vim.fn.getpid(), uv.hrtime() % 1000000)
  local ok_write = pcall(vim.fn.writefile, { encoded }, tmp_path)
  if not ok_write then
    return false, "Failed to write temporary state file"
  end

  local renamed, rename_err = uv.fs_rename(tmp_path, path)
  if not renamed then
    pcall(uv.fs_unlink, tmp_path)
    return false, tostring(rename_err or "Failed to rename state file")
  end

  return true, nil
end

---@param cfg? InstantMateConfig
---@return string?
function M.get_selected_agent(cfg)
  local state = M.load(cfg)
  return state.selected_agent
end

---@param agent_name? string
---@param cfg? InstantMateConfig
---@return boolean, string?
function M.set_selected_agent(agent_name, cfg)
  if cfg and cfg.persist_selection == false then
    return true, nil
  end
  local state = M.load(cfg)
  state.selected_agent = clean_str(agent_name)
  return M.save(state, cfg)
end

---@param agent_name string
---@param model? string
---@param effort? string
---@param cfg? InstantMateConfig
---@return boolean, string?
function M.set_selection(agent_name, model, effort, cfg)
  if cfg and cfg.persist_selection == false then
    return true, nil
  end
  if type(agent_name) ~= "string" or agent_name == "" then
    return false, "Invalid agent name"
  end

  local state = M.load(cfg)
  state.selected_agent = agent_name
  local m = clean_str(model)
  local e = clean_str(effort)
  if m or e then
    state.agents[agent_name] = {
      model = m,
      effort = e,
    }
  else
    state.agents[agent_name] = nil
  end
  return M.save(state, cfg)
end

---@param agent_name string
---@param cfg? InstantMateConfig
---@return InstantMateAgentSelection?
function M.get_agent_selection(agent_name, cfg)
  if type(agent_name) ~= "string" or agent_name == "" then
    return nil
  end
  local state = M.load(cfg)
  return state.agents[agent_name]
end

---@param agent_name string
---@param model? string
---@param effort? string
---@param cfg? InstantMateConfig
---@return boolean, string?
function M.set_agent_selection(agent_name, model, effort, cfg)
  if cfg and cfg.persist_selection == false then
    return true, nil
  end
  if type(agent_name) ~= "string" or agent_name == "" then
    return false, "Invalid agent name"
  end

  local state = M.load(cfg)
  local m = clean_str(model)
  local e = clean_str(effort)
  if m or e then
    state.agents[agent_name] = {
      model = m,
      effort = e,
    }
  else
    state.agents[agent_name] = nil
  end
  return M.save(state, cfg)
end

---@param agent_name string
---@param cfg? InstantMateConfig
---@return boolean, string?
function M.clear_agent_selection(agent_name, cfg)
  return M.set_agent_selection(agent_name, nil, nil, cfg)
end

return M
