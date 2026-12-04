-- Closing files ("tabs" in the bufferline) without breaking the layout.
--
-- Plain :bd closes every window that shows the file, so next to the file
-- tree you'd be left in the tree with no file on screen, and in the tree it
-- deletes the tree itself. Here:
-- - windows that showed the file switch to the tab on its left (on its right
--   if it was the first), and the cursor stays where it was;
-- - only when no other file is open does the window close (you end up in the
--   tree), or become empty if it's the only window;
-- - from the file tree it acts on the tab selected in the bufferline (the
--   file in the window you came from); in other windows that aren't tabs
--   (help, quickfix, the output split, ...) it does nothing and says so;
-- - unsaved changes are never thrown away by <leader>bd, the bufferline's x
--   or right-click: they only offer "Save & close" or "Cancel" (the default).
--   Discarding takes a deliberate key, <leader>bX, and only for that one tab.
local M = {}

local function is_file(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == ""
end

-- open files in bufferline order (left to right). bufferline only updates its
-- list when it redraws, so files it doesn't know about yet are added after
-- it, in the order they were opened
local function files_in_order()
  local list, seen = {}, {}
  local ok, bl = pcall(require, "bufferline")
  if ok and bl.get_elements then
    for _, e in ipairs(bl.get_elements().elements or {}) do
      if is_file(e.id) and not seen[e.id] then
        table.insert(list, e.id)
        seen[e.id] = true
      end
    end
  end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if is_file(b) and not seen[b] then table.insert(list, b) end
  end
  return list
end

-- The tab the command is about: the current file; from the file tree, the
-- tab selected in the bufferline (the file in the window you came from, else
-- any window of this tab showing a file). In other windows that aren't tabs
-- (help, quickfix, the output split, ...) nothing: a key acting on a file you
-- can't see from there would be a surprise. Returns nil and a message then.
---@return integer?, string?
local function target_file()
  local cur = vim.api.nvim_get_current_buf()
  if is_file(cur) then return cur end
  if vim.bo[cur].filetype ~= "NvimTree" then
    return nil, "This window isn't a tab; close it with :q"
  end
  local prev = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev ~= 0 and is_file(vim.api.nvim_win_get_buf(prev)) then
    return vim.api.nvim_win_get_buf(prev)
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local b = vim.api.nvim_win_get_buf(w)
    if is_file(b) then return b end
  end
  return nil, "No tab to close"
end

local function display_name(buf)
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
  return name ~= "" and name or "[No Name]"
end

-- Unsaved changes: offer to save, never to discard. Returns true when the tab
-- may close (no changes, or saved), false when it must stay open.
local function settle_unsaved(buf)
  if not vim.bo[buf].modified then return true end
  -- default (Enter / Esc) is Cancel: nothing happens unless you choose to save
  local choice = vim.fn.confirm(
    ("%s has unsaved changes.\n(To throw them away, close it with <leader>bX)"):format(display_name(buf)),
    "&Save and close\n&Cancel", 2)
  if choice ~= 1 then return false end
  if vim.api.nvim_buf_get_name(buf) == "" then
    vim.notify("This tab has no file name yet: save it with :w <name> first", vim.log.levels.WARN)
    return false
  end
  -- silent: right after the dialog, the "written" message would otherwise
  -- trigger a "Press ENTER" prompt (errors still come through pcall)
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function() vim.cmd("silent write") end)
  if not ok then
    vim.notify(tostring(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

local function non_float_wins(tab)
  return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative == "" end,
    vim.api.nvim_tabpage_list_wins(tab))
end

---Close a file, keeping windows in place. Without `buf`: the current file
---(or, from the tree, the selected one).
---@param buf? integer
---@param opts? { discard?: boolean } discard: throw away unsaved changes (only <leader>bX)
function M.close(buf, opts)
  local why
  if not buf then buf, why = target_file() end
  if not is_file(buf) then
    vim.notify(why or "No tab to close", vim.log.levels.INFO)
    return
  end
  if not (opts and opts.discard) and not settle_unsaved(buf) then return end
  local name, discarding = display_name(buf), vim.bo[buf].modified -- still modified here only with discard

  local order = files_in_order()
  local idx
  for i, b in ipairs(order) do if b == buf then idx = i end end
  -- the tab on the left, or on the right when it was the first one
  local replacement = idx and (order[idx - 1] or order[idx + 1])
  if not replacement then
    for _, b in ipairs(order) do if b ~= buf then replacement = b break end end
  end

  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_win_is_valid(win) then
      if replacement then
        vim.api.nvim_win_set_buf(win, replacement)
      elseif #non_float_wins(vim.api.nvim_win_get_tabpage(win)) > 1 then
        vim.api.nvim_win_close(win, true) -- last file: leave the tree (or other windows)
      else
        vim.api.nvim_win_call(win, function() vim.cmd("enew") end)
      end
    end
  end
  -- not shown anywhere any more, so :bdelete can't close a window; it keeps
  -- the file's marks and jumplist like a normal :bd. The ! is only reached
  -- with no unsaved changes left, or with discard (<leader>bX).
  pcall(vim.cmd, "bdelete! " .. buf)
  if discarding then
    vim.notify(("Closed %s, unsaved changes discarded"):format(name), vim.log.levels.WARN)
  end
end

---<leader>bX: close only this tab, throwing away its unsaved changes.
function M.discard_and_close()
  local buf, why = target_file()
  if not is_file(buf) then
    vim.notify(why or "No tab to close", vim.log.levels.INFO)
    return
  end
  local name, had_changes = display_name(buf), vim.bo[buf].modified
  M.close(buf, { discard = true })
  if not had_changes then vim.notify(("Closed %s (it had no unsaved changes)"):format(name), vim.log.levels.INFO) end
end

---Close every other file, keeping the current one (or, from the tree, the
---selected one). Files with unsaved changes are kept, and listed.
function M.close_others()
  local keep, why = target_file()
  if not is_file(keep) then
    vim.notify(why or "No tab to keep", vim.log.levels.INFO)
    return
  end
  local kept_unsaved = {}
  for _, b in ipairs(files_in_order()) do
    if b ~= keep then
      if vim.bo[b].modified then
        table.insert(kept_unsaved, vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b), ":t"))
      else
        -- windows that show it (e.g. a split) switch to the kept file
        for _, win in ipairs(vim.fn.win_findbuf(b)) do vim.api.nvim_win_set_buf(win, keep) end
        pcall(vim.cmd, "bdelete " .. b)
      end
    end
  end
  if #kept_unsaved > 0 then
    vim.notify("Kept (unsaved changes): " .. table.concat(kept_unsaved, ", ")
      .. ". Save them, or close one with <leader>bX to discard its changes", vim.log.levels.WARN)
  end
end

return M
