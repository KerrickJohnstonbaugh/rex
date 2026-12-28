-- Rex config emulating my tmux.conf and its plugins, on Windows (WSL) and macOS.
-- Lives at %AppData%\rex\init.lua on Windows and ~/.config/rex/init.lua on macOS.
-- Prefix is ctrl+b. Keys are written unshifted: shift+5 is %, shift+' is ".
-- After editing: ctrl+b shift+r, or `rex config reload` (rex.exe in WSL).

local TERMINAL = "com.superlogical.terminal"
local SHELL    = "com.superlogical.terminal.shell"
local WSL_HOME = "/home/kerrick"
local WINDOWS  = package.config:sub(1, 1) == "\\"

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function check(result, err)
  if err ~= nil then error(err, 0) end
  return result
end

-- On Windows, Rex only sees wsl.exe, not the program inside it, so
-- vim-tmux-navigator's `ps` check can't work there. Neovim is recognised by the
-- terminal modes it turns on: it is the full-screen program that asks for
-- in-band size reports. Plain vim uses bracketed paste with cursor-key mode
-- (less and man don't use bracketed paste).
local function is_vim(block_id)
  local r = rex.block.call(TERMINAL, "modes", { block_id = block_id })
  if not r or r.screen ~= "alternate" then return false end
  local on = {}
  for _, m in ipairs(r.modes) do on[m.name] = m.set end
  return on.in_band_size_reports or (on.bracketed_paste and on.cursor_keys) or false
end

-- The directory to open a new pane in, as a value for `wsl.exe --cd`.
local function current_dir(block_id)
  if not block_id then return "~" end
  local at = { block_id = block_id }

  -- 1. What the shell reported (panes opened by this file do, see wsl_shell).
  local p = rex.block.call(TERMINAL, "pwd", at)
  if p and p.pwd and p.owner and p.owner.name == "wsl.exe" then
    local path = p.pwd:match("^file://[^/]*(/.*)$")
    if path then
      return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
    end
  end

  -- 2. The "user@host: ~/dir" title that Ubuntu's .bashrc sets.
  local t = rex.block.call(TERMINAL, "title", at)
  if t and t.title then
    local path = t.title:match("^[^@%s]+@[^:%s]+: ([~/].*)$")
    if path then return (path:gsub("^~/", WSL_HOME .. "/")) end
  end

  -- 3. A pane that isn't in WSL: its Windows directory.
  local proc = rex.block.call(TERMINAL, "process", at)
  local fg = proc and proc.foreground
  if fg and fg.name ~= "wsl.exe" and fg.cwd then return fg.cwd end

  return "~"
end

-- A WSL login shell that reports its directory to Rex before each prompt.
local function wsl_shell(dir)
  return {
    flavor  = SHELL,
    options = {
      shell   = "none",
      command = { "wsl.exe", "--cd", dir },
      env     = {
        PROMPT_COMMAND = [[printf '\033]7;file://%s%s\033\\' "$HOSTNAME" "${PWD//%/%25}"]],
        WSLENV         = "PROMPT_COMMAND",
      },
    },
  }
end

---------------------------------------------------------------------------
-- Actions (the wsl_ ones are only for Windows)
---------------------------------------------------------------------------

if WINDOWS then

rex.action{
  name  = "wsl_split",
  title = "Split Pane in WSL (Current Directory)",
  args  = { direction = "string" },
  run   = function(ctx, args)
    local direction = args.direction
    if direction == "auto" then
      local s = rex.block.call(TERMINAL, "size", { block_id = ctx.block_id })
      direction = (s and s.columns and s.rows and s.columns < s.rows * 2) and "down" or "right"
    end
    check(rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = direction == "down" and "vertical" or "horizontal",
      side      = "after",
      layout    = { block = wsl_shell(current_dir(ctx.block_id)) },
      focus     = true,
    })
  end,
}

rex.action{
  name  = "wsl_tab",
  title = "New Tab in WSL",
  run   = function(ctx, args)
    check(rex.session.new_window{ layout = { block = wsl_shell("~") } })
  end,
}

end

-- tmux's swap-pane -U / -D: trade places with the previous or next pane.
rex.action{
  name  = "swap_pane",
  title = "Swap Pane with Previous or Next",
  args  = { offset = "integer" },
  run   = function(ctx, args)
    local view = check(rex.session.view{})
    for _, w in ipairs(view.windows) do
      if w.window_id == view.active_window_id then
        local ids, at = {}, nil
        for _, layer in ipairs(w.layers) do
          if layer.kind == "tiled" then
            for _, b in ipairs(layer.blocks) do
              ids[#ids + 1] = b.block_id
              if b.block_id == w.focused_block_id then at = #ids end
            end
          end
        end
        if at and #ids > 1 then
          check(rex.session.swap_blocks{
            block_id       = ids[at],
            other_block_id = ids[(at - 1 + args.offset) % #ids + 1],
          })
        end
      end
    end
  end,
}

-- tmux's last-pane, last-window and switch-client -l: step back to whatever
-- had focus before. Doing it again returns.
local function focus_last(filter)
  return rex.call("server.focus_history.reverse", filter)
end

local function active_window()
  return check(rex.session.view{}).active_window_id
end

rex.action{
  name  = "last_pane",
  title = "Go to Last Pane",
  run   = function(ctx, args)
    check(focus_last{ session_id = ctx.session_id, window_id = active_window() })
  end,
}

rex.action{
  name  = "last_tab",
  title = "Go to Last Tab",
  run   = function(ctx, args)
    check(focus_last{ session_id = ctx.session_id, not_window_id = active_window() })
  end,
}

---------------------------------------------------------------------------
-- No prefix
---------------------------------------------------------------------------

-- bind -n M-H previous-window / bind -n M-L next-window
rex.bind("alt+shift+h", "client.tab.previous")
rex.bind("alt+shift+l", "client.tab.next")

-- vim-tmux-navigator: hand the key to (n)vim, otherwise move between panes.
-- Returning false sends the key on to the terminal.
for key, direction in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  rex.bind("ctrl+" .. key, function(ctx, ev)
    if is_vim(ctx.block_id) then return false end
    rex.session.focus_direction{ direction = direction, wrap = true }
    return true
  end)
end

rex.bind("ctrl+\\", function(ctx, ev)
  if is_vim(ctx.block_id) then return false end
  rex.invoke("last_pane")
  return true
end)

if WINDOWS then
  -- Neovim uses <M-k> (:cprev); Rex's default there on Windows is the session
  -- switcher, which is still on ctrl+b s.
  rex.bind("alt+k", "pane.send_key", { key = "alt+k" })

  -- Windows Terminal: alt+shift+d splits automatically.
  rex.bind("alt+shift+d", "wsl_split", { direction = "auto" })
end

---------------------------------------------------------------------------
-- Prefix: ctrl+b
---------------------------------------------------------------------------

local function prefix(key, action, args) rex.bind("ctrl+b>" .. key, action, args) end

prefix("ctrl+b", "pane.send_key", { key = "ctrl+b" })
prefix("ctrl+l", "pane.send_key", { key = "ctrl+l" }) -- navigator: clear screen

-- Windows (Rex tabs)
prefix("c", WINDOWS and "wsl_tab" or "client.tab.new")
prefix("n", "client.tab.next")
prefix("p", "client.tab.previous")
prefix("ctrl+n", "client.tab.next")     -- tmux-sensible
prefix("ctrl+p", "client.tab.previous") -- tmux-sensible
for i = 1, 9 do prefix(tostring(i), "client.tab.goto", { index = i }) end
prefix(",", "client.tab.rename")
prefix("shift+7", "client.tab.close")   -- &
prefix("w", WINDOWS and "client.tab.switch" or "pane.go_to") -- no tab picker on macOS
prefix("l", "last_tab")
prefix("b", "last_tab")                 -- tmux-sensible

-- Panes
local split = WINDOWS and "wsl_split" or "pane.split"
prefix("shift+5", split, { direction = "right" }) -- %
prefix("shift+'", split, { direction = "down" })  -- "
prefix("x", "pane.close")
prefix("z", "pane.zoom")
prefix("o", "pane.focus_next")
prefix(";", "last_pane")
prefix("shift+1", "pane.move_to_new_tab")               -- !
prefix("shift+e", "pane.balance")
prefix("shift+[", "swap_pane", { offset = -1 })         -- {
prefix("shift+]", "swap_pane", { offset = 1 })          -- }
for _, d in ipairs{ "left", "right", "up", "down" } do
  prefix(d, "pane.focus", { direction = d })
  prefix("ctrl+" .. d, "pane.resize", { direction = d, amount = 1 })
  prefix("alt+" .. d, "pane.resize", { direction = d, amount = 5 })
end

-- Sessions
prefix("s", "session.switch")
prefix("shift+4", "session.rename")   -- $
prefix("shift+9", "session.previous") -- (
prefix("shift+0", "session.next")     -- )

-- Copy mode. v, ctrl+v and y already work as in tmux.conf by default.
prefix("[", "pane.copy_mode.enter")
prefix("]", "pane.paste")

-- Other
prefix("shift+;", "client.palette.toggle") -- : (closest thing to a command prompt)
prefix("shift+r", "client.config.reload")  -- tmux-sensible
