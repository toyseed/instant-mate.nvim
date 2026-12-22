if vim.g.loaded_instant_mate == 1 then
  return
end
vim.g.loaded_instant_mate = 1

---@param cmd_opts table
---@return { start_line: integer, end_line: integer }?
local function extract_range(cmd_opts)
  if cmd_opts.range and cmd_opts.range > 0 then
    return {
      start_line = cmd_opts.line1,
      end_line = cmd_opts.line2,
    }
  end
  return nil
end

vim.api.nvim_create_user_command("InstantMate", function(cmd_opts)
  local agent = (cmd_opts.args and cmd_opts.args ~= "") and vim.trim(cmd_opts.args) or nil
  require("instant-mate").toggle({
    agent = agent,
    range = extract_range(cmd_opts),
  })
end, {
  nargs = "?",
  range = true,
  desc = "Open or smart-toggle instant-mate panel (attaches Visual selection if active)",
  complete = function(arg_lead)
    local names = require("instant-mate.adapters").list_names()
    table.insert(names, 1, "auto")
    return vim.tbl_filter(function(name)
      return vim.startswith(name, arg_lead)
    end, names)
  end,
})

vim.api.nvim_create_user_command("InstantMateSelect", function(cmd_opts)
  require("instant-mate").select_agent({
    range = extract_range(cmd_opts),
  })
end, {
  nargs = 0,
  range = true,
  desc = "Select an installed coding agent and open instant-mate panel",
})

vim.api.nvim_create_user_command("InstantMateModel", function(cmd_opts)
  local agent = (cmd_opts.args and cmd_opts.args ~= "") and vim.trim(cmd_opts.args) or nil
  require("instant-mate").select_model({
    agent = agent,
  })
end, {
  nargs = "?",
  desc = "Select model and reasoning effort via popup",
  complete = function(arg_lead)
    local names = require("instant-mate.adapters").list_names()
    return vim.tbl_filter(function(name)
      return vim.startswith(name, arg_lead)
    end, names)
  end,
})

vim.api.nvim_create_user_command("InstantMatePreview", function()
  require("instant-mate").open_preview()
end, {
  nargs = 0,
  desc = "Open rendered Markdown and Mermaid preview of the session in browser",
})

vim.api.nvim_create_user_command("InstantMateToggleNumber", function()
  require("instant-mate").toggle_line_numbers()
end, {
  nargs = 0,
  desc = "Toggle line numbers in the instant-mate output pane",
})

vim.api.nvim_create_user_command("InstantMateClose", function()
  require("instant-mate").close()
end, {
  nargs = 0,
  desc = "Close instant-mate panel and permanently end the session",
})
