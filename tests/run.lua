-- Scripted checks, run inside a real Neovim (TUI in a private tmux, see
-- tests/check.sh) with g:neovide faked so every GUI key exists. Keys are
-- typed with nvim_input, the same path a keyboard takes. One line per check
-- goes to $TEST_OUT: "PASS name" or "FAIL name: detail".
local api = vim.api
local out_path = vim.env.TEST_OUT or "/tmp/nvnext/results.txt"
local proj = vim.env.TEST_PROJ or "/tmp/nvnext/proj"
local only = vim.env.TEST_ONLY
local super = require("util").chord

local function log(line)
  local f = io.open(out_path, "a")
  if f then
    f:write(line, "\n")
    f:close()
  end
end

local co
local function wait(ms)
  vim.defer_fn(function()
    local ok, err = coroutine.resume(co)
    if not ok then
      log("FAIL runner: " .. tostring(err))
    end
  end, ms or 120)
  coroutine.yield()
end

---Type keys (key notation), then let Neovim process them.
local function press(keys, ms)
  api.nvim_input(keys)
  wait(ms or 150)
end

---Wait, 50 ms at a time, until cond() holds or ms (default 3000) pass. For
---work whose length depends on the machine's load, where a fixed wait loses
---the race: in a full run at load 16 the tree was not yet focused 300 ms
---after the first Alt+B (2026-11-19); run alone, the same check passed.
local function wait_until(cond, ms)
  local waited = 0
  while not cond() and waited < (ms or 3000) do
    wait(50)
    waited = waited + 50
  end
end

local function tree_focused()
  return vim.bo.filetype == "NvimTree"
end

local function mode()
  return api.nvim_get_mode().mode
end

local function floats()
  return #vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative ~= ""
      and api.nvim_win_get_config(w).focusable ~= false
      and vim.bo[api.nvim_win_get_buf(w)].filetype ~= "cmd"
      and vim.bo[api.nvim_win_get_buf(w)].filetype ~= "msg"
  end, api.nvim_list_wins())
end

local function wins()
  return vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative == ""
  end, api.nvim_tabpage_list_wins(0))
end

local function win_of(pred)
  for _, w in ipairs(wins()) do
    if pred(w, api.nvim_win_get_buf(w)) then
      return w
    end
  end
end

local function is_term(w)
  return vim.bo[api.nvim_win_get_buf(w)].buftype == "terminal"
end

local function editor_win()
  return win_of(function(w)
    return not is_term(w)
  end)
end

local function tree_win()
  return win_of(function(_, b)
    return vim.bo[b].filetype == "NvimTree"
  end)
end

local function name_of(w)
  return vim.fn.fnamemodify(api.nvim_buf_get_name(api.nvim_win_get_buf(w)), ":t")
end

-- The command line's window (ui2's, floating, so not in wins()).
local function cmd_win()
  for _, w in ipairs(api.nvim_list_wins()) do
    if vim.bo[api.nvim_win_get_buf(w)].filetype == "cmd" then
      return w
    end
  end
end

-- A window's own 'fillchars' ("" = it uses the global value).
local function lfc(w)
  return api.nvim_get_option_value("fillchars", { scope = "local", win = w })
end

local function sizes()
  local s = {}
  for _, w in ipairs(wins()) do
    s[w] = api.nvim_win_get_width(w) .. "x" .. api.nvim_win_get_height(w)
  end
  return s
end

-- Resize the test's tmux window (check.sh starts it at 200x50) to `cols`
-- columns, as a window resize would.
local function screen(cols)
  vim.fn.system { "tmux", "resize-window", "-x", tostring(cols), "-y", "50" }
  wait(500)
end

-- Back to one editor pane showing a.ml, Normal mode, no tree, no terminals.
local function reset()
  vim.cmd "stopinsert"
  api.nvim_input "<C-\\><C-n><Esc>"
  wait(80)
  pcall(vim.cmd, "silent! tabonly")
  pcall(function()
    require("nvim-tree.api").tree.close()
  end)
  pcall(vim.cmd, "silent! only")
  vim.cmd("cd " .. proj)
  vim.cmd "edit! a.ml"
  for _, b in ipairs(api.nvim_list_bufs()) do
    if b ~= api.nvim_get_current_buf() then
      pcall(api.nvim_buf_delete, b, { force = true })
    end
  end
  vim.cmd "messages clear"
  vim.v.errmsg = ""
  wait(80)
end

local checks = {}
local function check(name, fn)
  checks[#checks + 1] = { name = name, fn = fn }
end

local function expect(cond, detail)
  if not cond then
    error(detail or "expectation failed", 0)
  end
end

-- Editor left, terminal right (Alt+Return from a wide pane).
local function editor_and_terminal()
  press(super "CR", 400)
  local term = win_of(is_term)
  expect(term, "Alt+Return made no terminal")
  return term
end

-- Up to 10 s for a language server to attach to buf and go idle.
local function wait_for_lsp(buf)
  for _ = 1, 40 do
    wait(250)
    if #vim.lsp.get_clients { bufnr = buf } > 0 and vim.lsp.status() == "" then
      return
    end
  end
end

local function picker_active()
  return MiniPick ~= nil and MiniPick.is_picker_active()
end

-- ── Friction principles ───────────────────────────────────────────────────

-- First, while nothing has used it yet: the finder loads on first use.
check("The finder loads on first use (:Pick and vim.ui.select work before)", function()
  expect(MiniPick == nil, "mini.pick was loaded at start")
  press(" ff", 600)
  expect(picker_active(), "<leader>ff opened no picker")
  press("<Esc>", 200)
  expect(vim.ui.select ~= nil, "no vim.ui.select")
end)

check("stray keys in the tree: no popups, at most one short line each", function()
  press(super "b", 300)
  wait_until(tree_focused)
  expect(tree_focused(), "tree not focused")
  local before = floats()
  local stray = {
    "i",
    "u",
    "J",
    "Q",
    "s",
    "S",
    "X",
    "z",
    "Z",
    "e",
    "m",
    "t",
    "w",
    "b",
    "n",
    "<Del>",
    "g",
    "F",
  }
  local bad = {}
  for _, k in ipairs(stray) do
    vim.cmd "messages clear"
    -- Key and Esc in one go: keys like m, g, z wait for one more key, and
    -- while they wait Neovim runs no timers (this runner would stall).
    press(k .. "<Esc>", 80)
    local msgs = vim.split(vim.trim(vim.fn.execute "messages"), "\n", { trimempty = true })
    if #msgs > 1 then
      bad[#bad + 1] = k .. " => " .. #msgs .. " lines: " .. table.concat(msgs, " / ")
    end
  end
  expect(floats() == before, "floats appeared: " .. floats() - before)
  expect(#bad == 0, table.concat(bad, "; "))
end)

check("stray keys in an editor: unmapped leader and Alt keys do nothing", function()
  local tick = vim.b.changedtick
  local before = floats()
  for _, k in ipairs { "<leader>y", "<leader>q", super "y", super "u", super "x", super "d", super "g", super "S-x" } do
    press(k .. "<Esc>", 150)
  end
  press("i", 50)
  for _, k in ipairs { super "u", super "x", super "d" } do
    press(k, 100)
  end
  expect(mode() == "i", "an Alt key left Insert mode")
  press("<Esc>", 50)
  expect(floats() == before, "a float opened")
  expect(vim.b.changedtick == tick, "the file changed")
end)

check("pane focus works the same from Normal, Insert, Visual and Terminal", function()
  local term = editor_and_terminal()
  local editor = editor_win()
  local failed = {}
  for _, k in ipairs { "<C-h>", super "Left" } do
    -- from Terminal mode (the terminal just opened is in it)
    api.nvim_set_current_win(term)
    vim.cmd "startinsert"
    wait(100)
    expect(mode() == "t", "terminal not in Terminal mode")
    press(k)
    if api.nvim_get_current_win() ~= editor then
      failed[#failed + 1] = k .. " from Terminal"
    end
    -- from Insert
    press "i"
    press(k == "<C-h>" and "<C-l>" or super "Right")
    if api.nvim_get_current_win() ~= term then
      failed[#failed + 1] = k .. " pair from Insert"
    end
    expect(mode() == "t", "landing in a terminal should type: mode " .. mode())
    -- from Visual
    api.nvim_set_current_win(editor)
    vim.cmd "stopinsert"
    wait(60)
    press "v"
    press(k == "<C-h>" and "<C-l>" or super "Right")
    if api.nvim_get_current_win() ~= term then
      failed[#failed + 1] = k .. " pair from Visual"
    end
  end
  expect(#failed == 0, table.concat(failed, ", "))
end)

check("every pane and tab key is mapped in Normal, Insert, Visual, Select and Terminal", function()
  local keys = {
    "<C-h>",
    "<C-j>",
    "<C-k>",
    "<C-l>",
    "<C-Left>",
    "<C-Right>",
    "<C-Up>",
    "<C-Down>",
    "<C-Tab>",
    "<C-S-Tab>",
    "<F5>",
  }
  for _, k in ipairs {
    "Left",
    "Right",
    "Up",
    "Down",
    "S-Left",
    "S-Right",
    "S-Up",
    "S-Down",
    "CR",
    "f",
    "j",
    "w",
    "t",
    "S-t",
    "p",
    "S-p",
    "S-f",
    "b",
    "o",
    "s",
    "1",
    "9",
  } do
    keys[#keys + 1] = super(k)
  end
  local missing = {}
  for _, k in ipairs(keys) do
    for _, m in ipairs { "n", "i", "x", "s", "t" } do
      if vim.fn.maparg(k, m) == "" then
        missing[#missing + 1] = m .. " " .. k
      end
    end
  end
  expect(#missing == 0, "missing: " .. table.concat(missing, ", "))
end)

check("no Esc Esc needed: a single Esc reaches the program in a terminal", function()
  editor_and_terminal()
  expect(vim.fn.maparg("<Esc>", "t") == "" and vim.fn.maparg("<Esc><Esc>", "t") == "", "Esc is mapped in Terminal mode")
end)

check("Alt/Cmd+W closes the focused thing: terminal pane", function()
  local term = editor_and_terminal()
  local buf = api.nvim_win_get_buf(term)
  local job = vim.b[buf].terminal_job_id
  api.nvim_set_current_win(term)
  press(super "w", 300)
  expect(not api.nvim_win_is_valid(term), "terminal window still open")
  expect(not api.nvim_buf_is_valid(buf), "terminal buffer still exists")
  expect(vim.fn.jobwait({ job }, 0)[1] ~= -1, "terminal job still running")
  expect(#wins() == 1, "panes left: " .. #wins())
end)

check("Alt/Cmd+W closes the focused thing: a tab in the editor", function()
  vim.cmd "edit b.ml"
  local b = api.nvim_get_current_buf()
  press(super "w", 200)
  expect(not api.nvim_buf_is_valid(b) or not vim.bo[b].buflisted, "b.ml still open")
  expect(name_of(0) == "a.ml", "shows " .. name_of(0) .. " instead of the previous tab")
  expect(#wins() == 1, "the editor pane closed")
end)

check("Alt/Cmd+W closes the focused thing: the tree, a split, a float, help", function()
  press(super "b", 300)
  wait_until(tree_focused)
  expect(tree_focused(), "tree not focused")
  press(super "w", 200)
  expect(not require("nvim-tree.api").tree.is_visible(), "tree still visible")
  vim.cmd "vsplit b.ml"
  local split = api.nvim_get_current_win()
  press(super "w", 200)
  expect(not api.nvim_win_is_valid(split), "split still open")
  vim.cmd "help help"
  local help = api.nvim_get_current_win()
  press(super "w", 200)
  expect(not api.nvim_win_is_valid(help), "help still open")
  local float = api.nvim_open_win(
    api.nvim_create_buf(false, true),
    true,
    { relative = "editor", row = 2, col = 2, width = 20, height = 3 }
  )
  press(super "w", 200)
  expect(not api.nvim_win_is_valid(float), "float still open")
end)

check("Ctrl+Arrow moves the divider toward the arrow (editor and terminal)", function()
  local term = editor_and_terminal()
  local editor = editor_win()
  local function divider()
    return api.nvim_win_get_width(editor)
  end
  api.nvim_set_current_win(editor)
  vim.cmd "stopinsert"
  wait(60)
  local d0 = divider()
  press "<C-Right>"
  expect(divider() > d0, "editor Ctrl+Right: divider did not move right")
  press "<C-Left><C-Left>"
  expect(divider() < d0, "editor Ctrl+Left: divider did not move left")
  -- From the terminal, in Terminal mode.
  api.nvim_set_current_win(term)
  vim.cmd "startinsert"
  wait(100)
  local d1 = divider()
  press "<C-Left>"
  expect(divider() < d1, "terminal Ctrl+Left: divider did not move left")
  press "<C-Right><C-Right>"
  expect(divider() > d1, "terminal Ctrl+Right: divider did not move right")
  expect(mode() == "t", "left Terminal mode: " .. mode())
  -- Stacked: editor over a terminal.
  press(super "w", 300)
  vim.cmd "stopinsert"
  vim.cmd "belowright 10split | terminal"
  wait(200)
  local top = editor_win()
  local h0 = api.nvim_win_get_height(top)
  press "<C-Up>"
  expect(api.nvim_win_get_height(top) < h0, "terminal Ctrl+Up: divider did not move up")
  press "<C-Down><C-Down>"
  expect(api.nvim_win_get_height(top) > h0, "terminal Ctrl+Down: divider did not move down")
end)

check("opening or closing the tree never resizes the other panes", function()
  vim.cmd "vsplit b.ml"
  vim.cmd "wincmd l"
  vim.cmd "belowright split README.md"
  local before = sizes()
  local left = vim.fn.win_getid(1)
  press(super "b", 300)
  local changed = {}
  for w, s in pairs(before) do
    if w ~= left and api.nvim_win_is_valid(w) and sizes()[w] ~= s then
      changed[#changed + 1] = name_of(w) .. " " .. s .. "->" .. sizes()[w]
    end
  end
  local left_h = before[left]:match "x(%d+)"
  expect(api.nvim_win_get_height(left) == tonumber(left_h), "the pane beside the tree changed height")
  press(super "b", 300)
  for w, s in pairs(before) do
    if api.nvim_win_is_valid(w) and sizes()[w] ~= s then
      changed[#changed + 1] = "after close " .. name_of(w) .. " " .. s .. "->" .. sizes()[w]
    end
  end
  expect(#changed == 0, table.concat(changed, "; "))
end)

check("opening or closing a terminal never resizes the other panes", function()
  vim.cmd "vsplit b.ml"
  local right = api.nvim_get_current_win()
  vim.cmd "wincmd h"
  local left = api.nvim_get_current_win()
  local before = sizes()
  api.nvim_set_current_win(right)
  press(super "CR", 400)
  expect(sizes()[left] == before[left], "left pane " .. before[left] .. " -> " .. sizes()[left])
  press(super "w", 300)
  expect(sizes()[left] == before[left], "after close: left pane " .. before[left] .. " -> " .. sizes()[left])
  expect(
    sizes()[right] == before[right],
    "after close: right pane " .. before[right] .. " -> " .. tostring(sizes()[right])
  )
end)

check("the focused pane is obvious: others dimmed, cursor line only in focus", function()
  vim.cmd "vsplit b.ml"
  local right = api.nvim_get_current_win()
  vim.cmd "wincmd h"
  wait(60)
  local left = api.nvim_get_current_win()
  expect(api.nvim_get_hl_ns { winid = left } == 0, "focused pane is dimmed")
  local ns = api.nvim_get_hl_ns { winid = right }
  expect(ns ~= 0, "unfocused pane is not dimmed")
  local dim = api.nvim_get_hl(ns, { name = "Normal" }).fg
  local full = api.nvim_get_hl(0, { name = "Normal" }).fg
  expect(dim and dim ~= full, "dimmed Normal text is the same colour")
  expect(next(api.nvim_get_hl(ns, { name = "CursorLine" })) == nil, "unfocused pane shows a cursor line")
  press "<C-l>"
  expect(
    api.nvim_get_hl_ns { winid = right } == 0 and api.nvim_get_hl_ns { winid = left } ~= 0,
    "focus swap did not swap dimming"
  )
end)

-- WCAG contrast ratio of two 0xRRGGBB colours.
local function contrast(a, b)
  local function lum(c)
    local function ch(x)
      x = x / 255
      return x <= 0.03928 and x / 12.92 or ((x + 0.055) / 1.055) ^ 2.4
    end
    return 0.2126 * ch(bit.rshift(c, 16) % 256) + 0.7152 * ch(bit.rshift(c, 8) % 256) + 0.0722 * ch(c % 256)
  end
  local x, y = lum(a), lum(b)
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
end

check("unfocused panes stay easy to read; the focused one has an accent title", function()
  press(super "b", 400)
  local tree = api.nvim_get_current_win()
  press("<C-l>", 200)
  vim.cmd "vsplit b.ml"
  local right = api.nvim_get_current_win()
  vim.cmd "wincmd h"
  wait(80)
  local left = api.nvim_get_current_win()
  local bg = api.nvim_get_hl(0, { name = "Normal" }).bg
  local ns = api.nvim_get_hl_ns { winid = right }
  local dim = api.nvim_get_hl(ns, { name = "Normal" }).fg
  local ratio = contrast(dim, bg)
  expect(ratio >= 7, ("unfocused text contrast %.1f:1, under 7:1"):format(ratio))
  -- Every pane has a title row; only the focused pane's is in the accent.
  local accent = api.nvim_get_hl(0, { name = "WinSeparatorHover", link = false }).fg
  local function title_fg(w)
    local space = api.nvim_get_hl_ns { winid = w }
    return api.nvim_get_hl(space, { name = "FocusTitle", link = false }).fg
  end
  for _, w in ipairs { left, right } do
    expect(vim.wo[w].winbar:find "focus", "pane " .. name_of(w) .. " has no title row")
  end
  expect(
    vim.wo[tree].winbar ~= "" and vim.fn.luaeval("require('explorer').winbar()"):find "FocusTitle",
    "the tree's title is not a focus title"
  )
  expect(title_fg(left) == accent, "focused title is not the accent")
  expect(title_fg(right) ~= accent and title_fg(tree) ~= accent, "an unfocused title is in the accent")
  -- The focused title is a tinted bar to the row's end, found at a glance.
  local title_bg = api.nvim_get_hl(api.nvim_get_hl_ns { winid = left }, { name = "FocusTitle", link = false }).bg
  expect(title_bg and title_bg ~= bg, "focused title row has no tint")
  expect(vim.fn.luaeval("require('focus').title()"):find "%%=$", "focused title tint stops at the name")
end)

check("Switching the focus cue leaves none of the old cue's colours behind", function()
  vim.cmd "vsplit b.ml"
  local win = api.nvim_get_current_win()
  local accent = api.nvim_get_hl(0, { name = "WinSeparatorHover", link = false }).fg
  local line = api.nvim_get_hl(0, { name = "WinSeparator", link = false }).fg
  local function fg(name)
    return api.nvim_get_hl(api.nvim_get_hl_ns { winid = win }, { name = name, link = false }).fg
  end
  local focus = require "focus"
  -- "divider" tints the focused pane's dividers; "number" must not keep them.
  focus.set_cue "divider"
  focus.set_cue "number"
  local sep = fg "WinSeparator"
  -- "number" puts the cursor's line number in the accent; "title" must not
  -- keep it, also while the pointer lights the pane's divider.
  focus.set_cue "title"
  focus.set_lit { [win] = true }
  local number = fg "CursorLineNr"
  focus.set_lit {}
  expect(sep == nil or sep == line, "divider then number: the focused pane's divider is still tinted")
  expect(number ~= accent, "number then title: a lit pane's line number is still in the accent")
end)

check("markup never hides words: markdown and org show every character", function()
  for _, file in ipairs { "README.md", "README.org" } do
    vim.cmd("edit " .. file)
    wait(400)
    expect(vim.wo.conceallevel == 0, file .. ": conceallevel " .. vim.wo.conceallevel)
    local comment = api.nvim_get_hl(0, { name = "Comment", link = false })
    local bg = api.nvim_get_hl(0, { name = "Normal" }).bg
    expect(comment.fg and comment.fg ~= bg, "comments are invisible")
  end
  vim.cmd "edit README.md"
  wait(200)
  -- The HTML comment line is drawn with a visible colour.
  local row = vim.fn.search "<!--"
  local caps = vim.inspect_pos(0, row - 1, 2)
  local groups = {}
  for _, c in ipairs(caps.treesitter) do
    groups[#groups + 1] = c.hl_group_link or c.hl_group
  end
  local nonzero = true
  for _, g in ipairs(groups) do
    local hl = api.nvim_get_hl(0, { name = g, link = false })
    if hl.fg and hl.fg == api.nvim_get_hl(0, { name = "Normal" }).bg then
      nonzero = false
    end
  end
  expect(nonzero, "comment text has the background colour")
end)

-- Where projects.lua keeps a folder's session.
local function session_file(dir)
  return vim.fn.stdpath "state" .. "/sessions/" .. vim.uv.fs_realpath(dir):gsub("[/\\:]", "%%") .. ".vim"
end

-- Another Neovim (a live process) has dir open. Returns the way to end it.
local function open_in_other_window(dir)
  local job = vim.fn.jobstart { "sleep", "30" }
  local open_dir = vim.env.XDG_STATE_HOME .. "/nvim/open-projects"
  local file = open_dir .. "/" .. vim.fn.jobpid(job)
  vim.fn.mkdir(open_dir, "p")
  vim.fn.writefile({ vim.uv.fs_realpath(dir) }, file)
  return function()
    vim.fn.jobstop(job)
    os.remove(file)
  end
end

check("a new window never reopens a project another window shows", function()
  local projects = require "projects"
  local a, b = proj .. "/sub-a", proj .. "/sub-b"
  vim.fn.mkdir(a, "p")
  vim.fn.mkdir(b, "p")
  vim.fn.mkdir(vim.fn.stdpath "state" .. "/sessions", "p")
  vim.fn.writefile({ '" test' }, session_file(b))
  vim.uv.sleep(1100)
  vim.fn.writefile({ '" test' }, session_file(a)) -- a is the newest
  local close_other = open_in_other_window(a)
  local got = projects.last_project()
  close_other()
  os.remove(session_file(a))
  os.remove(session_file(b))
  expect(got and vim.uv.fs_realpath(got) == vim.uv.fs_realpath(b), "reopened " .. tostring(got))
end)

check("library files are read-only with no diagnostics", function()
  local lib = vim.fn.expand "~/.opam/default/lib/base/list.mli"
  if not vim.uv.fs_stat(lib) then
    error("SKIP: " .. lib .. " missing", 0)
  end
  vim.cmd("edit " .. lib)
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  wait(1500)
  expect(vim.bo[buf].readonly, "not read-only")
  expect(#vim.lsp.get_clients { bufnr = buf } > 0, "no language server (hover would not work)")
  expect(#vim.diagnostic.get(buf) == 0, #vim.diagnostic.get(buf) .. " diagnostics shown")
end)

check("project files still get diagnostics", function()
  vim.cmd "edit broken.ml"
  local buf = api.nvim_get_current_buf()
  for _ = 1, 60 do
    wait(250)
    if #vim.diagnostic.get(buf) > 0 then
      break
    end
  end
  expect(#vim.diagnostic.get(buf) > 0, "no diagnostics on a broken project file")
end)

check("the tree shows the folder name and opens files in the last editor, no prompt", function()
  local term = editor_and_terminal()
  local editor = editor_win()
  -- Focus the terminal last, then open a file from the tree.
  api.nvim_set_current_win(term)
  press(super "b", 400)
  wait_until(tree_focused)
  expect(tree_focused(), "tree not focused")
  local first = api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
  local folder = vim.fn.fnamemodify(proj, ":t")
  expect(vim.trim(first):find(folder, 1, true) and #vim.trim(first) <= #folder + 4, "top line is '" .. first .. "'")
  local n = #wins()
  vim.fn.search "b.ml"
  press("<CR>", 400)
  expect(#wins() == n, "a window was added or removed")
  expect(api.nvim_get_current_win() == editor, "file did not open in the editor pane")
  expect(name_of(editor) == "b.ml", "editor shows " .. name_of(editor))
  expect(is_term(term) and api.nvim_win_is_valid(term), "the terminal pane was replaced")
  expect(floats() == 0, "a prompt or picker appeared")
end)

check("Alt/Cmd+O opens a folder", function()
  vim.fn.mkdir(proj .. "/sub-b", "p")
  press(super "o", 1500)
  expect(picker_active(), "no folder picker")
  press("proj/sub-b", 300)
  press("<CR>", 800)
  expect(vim.fn.getcwd():match "sub%-b$", "cwd is " .. vim.fn.getcwd())
  expect(require("nvim-tree.api").tree.is_visible(), "tree not shown for the folder")
  vim.cmd("cd " .. proj)
end)

-- ── Keymaps ───────────────────────────────────────────────────────────────

check("Alt+Arrows and Ctrl+H/J/K/L focus in all four directions", function()
  vim.cmd "vsplit b.ml | split README.md | wincmd k"
  local tr = api.nvim_get_current_win()
  press(super "Down")
  local br = api.nvim_get_current_win()
  expect(br ~= tr, "Alt+Down did not move")
  press "<C-k>"
  expect(api.nvim_get_current_win() == tr, "Ctrl+K did not move up")
  press "<C-j>"
  press(super "Up")
  expect(api.nvim_get_current_win() == tr, "Alt+Up did not move up")
  press(super "Left")
  local left = api.nvim_get_current_win()
  expect(left ~= tr and api.nvim_win_get_position(left)[2] == 0, "Alt+Left did not move left")
  press(super "Right")
  expect(api.nvim_win_get_position(api.nvim_get_current_win())[2] > 0, "Alt+Right did not move right")
end)

check("Alt+Shift+Arrows swap panes; sizes stay", function()
  vim.cmd "vsplit b.ml | wincmd h"
  local left = api.nvim_get_current_win()
  local before = sizes()
  press(super "S-Right")
  local right = api.nvim_get_current_win()
  expect(right ~= left and name_of(right) == "a.ml" and name_of(left) == "b.ml", "contents did not swap")
  expect(vim.deep_equal(before, sizes()), "sizes changed")
end)

check("Alt+Return opens a terminal on the longer side", function()
  press(super "CR", 400)
  expect(#wins() == 2, "panes: " .. #wins())
  local t = api.nvim_get_current_win()
  expect(is_term(t), "focus not in the terminal")
  expect(api.nvim_win_get_position(t)[2] > 0, "a wide pane did not split sideways")
  expect(mode() == "t", "terminal not ready to type")
  -- A tall pane splits downward (narrow this one first).
  api.nvim_win_set_width(t, 40)
  press(super "CR", 400)
  local t2 = api.nvim_get_current_win()
  expect(api.nvim_win_get_position(t2)[1] > api.nvim_win_get_position(t)[1], "a tall pane did not split downward")
end)

check("Ctrl+` toggles a full-width terminal panel at the bottom, from every mode", function()
  for _, m in ipairs { "n", "i", "x", "t" } do
    expect(vim.fn.maparg("<C-`>", m) ~= "", "Ctrl+` not mapped in mode " .. m)
  end
  vim.cmd "vsplit b.ml"
  local editor = api.nvim_get_current_win()
  local before = sizes()
  press("i", 50)
  press("<C-`>", 400)
  local p = api.nvim_get_current_win()
  expect(is_term(p), "focus not in a terminal")
  expect(mode() == "t", "panel not ready to type")
  expect(api.nvim_win_get_width(p) == vim.o.columns, "panel not full width: " .. api.nvim_win_get_width(p))
  local row = api.nvim_win_get_position(p)[1]
  for _, w in ipairs(wins()) do
    expect(w == p or api.nvim_win_get_position(w)[1] < row, "a pane sits below the panel")
  end
  local job = vim.b.terminal_job_id
  -- Focused: Ctrl+` hides it, the shell keeps running, sizes come back.
  press("<C-`>", 300)
  expect(api.nvim_get_current_win() == editor, "focus did not go back to the editor")
  expect(#wins() == 2, "panel still shows: " .. #wins() .. " panes")
  for w, s in pairs(before) do
    expect(sizes()[w] == s, "pane " .. w .. " " .. s .. " -> " .. tostring(sizes()[w]))
  end
  -- From a selection: the same shell comes back. Not focused: Ctrl+` focuses it.
  press("v", 50)
  press("<C-`>", 300)
  expect(vim.b.terminal_job_id == job, "a new shell instead of the same one")
  local shown = api.nvim_get_current_win()
  press(super "Up", 200)
  expect(api.nvim_get_current_win() ~= shown, "Alt+Up did not leave the panel")
  press("<C-`>", 200)
  expect(api.nvim_get_current_win() == shown, "Ctrl+` with the panel shown but not focused did not focus it")
end)

check("Alt+B with the panel shown or the editor split top/bottom: tree full size, panel full width", function()
  press(super "b", 400)
  if not tree_win() then
    press(super "b", 400)
  end
  local width = api.nvim_win_get_width(tree_win())
  press("<C-`>", 400)
  press(super "b", 300)
  expect(not tree_win(), "Alt+B did not hide the tree")
  press(super "b", 400)
  local t = tree_win()
  expect(
    t and api.nvim_win_get_width(t) == width,
    "tree came back " .. (t and api.nvim_win_get_width(t) or 0) .. " wide, not " .. width
  )
  expect(t and api.nvim_get_current_win() == t, "focus not in the tree")
  local panel = win_of(is_term)
  expect(panel and api.nvim_win_get_width(panel) == vim.o.columns, "panel not full width after the tree came back")
  expect(
    t and panel and api.nvim_win_get_position(t)[1] + api.nvim_win_get_height(t) < api.nvim_win_get_position(panel)[1],
    "the tree runs down past the panel"
  )
  api.nvim_set_current_win(panel)
  press("<C-`>", 300)
  -- Two editors along the tree's edge, one above the other.
  require("panes").editor()
  vim.cmd "split b.ml"
  press(super "b", 300)
  press(super "b", 400)
  t = tree_win()
  expect(
    t and api.nvim_win_get_width(t) == width,
    "with a top/bottom split the tree came back " .. (t and api.nvim_win_get_width(t) or 0) .. " wide"
  )
end)

check("Alt+F zooms a pane and brings the layout back", function()
  vim.cmd "vsplit b.ml"
  local layout = vim.fn.winlayout()
  press(super "f", 200)
  expect(#wins() == 1, "zoom shows " .. #wins() .. " panes")
  press(super "f", 200)
  expect(vim.deep_equal(vim.fn.winlayout(), layout), "layout changed after unzoom")
end)

check("Space z zooms the split alone and back, from Normal and Visual; one pane stays put", function()
  vim.cmd "only | vsplit b.ml"
  local layout = vim.fn.winlayout()
  press(" z", 300)
  expect(#wins() == 1 and #api.nvim_list_tabpages() == 2, "Space z shows " .. #wins() .. " panes")
  press(" z", 300)
  expect(#api.nvim_list_tabpages() == 1 and vim.deep_equal(vim.fn.winlayout(), layout), "layout changed after unzoom")
  press("v", 50)
  press(" z", 300)
  expect(#wins() == 1 and mode() == "n", "from Visual: " .. #wins() .. " panes, mode " .. mode())
  press(" z", 300)
  expect(vim.deep_equal(vim.fn.winlayout(), layout), "layout changed after the Visual unzoom")
  vim.cmd "only"
  local before = floats()
  press(" z", 300)
  expect(#api.nvim_list_tabpages() == 1 and floats() == before, "one pane: Space z opened a tab or a float")
end)

-- Inside herdr (or tmux) Alt+F fills the terminal: with splits it zooms the
-- split and the herdr pane together. herdr itself is stubbed out: vim.system
-- only counts the zoom toggles, so the live herdr is never reached.
check("Alt+F inside herdr: split and pane zoom together, any zoom goes back, Space z leaves the pane", function()
  local util, panes = require "util", require "panes"
  local saved = { util.in_mux, util.in_herdr, util.in_tmux, panes.mux_zoomed, vim.system }
  local pane_zoomed, calls, other = false, 0, {}
  util.in_mux, util.in_herdr, util.in_tmux = true, true, false
  panes.mux_zoomed = function()
    return pane_zoomed
  end
  vim.system = function(argv, ...)
    if argv[1] == "herdr" then
      if table.concat(argv, " ") == "herdr pane zoom --current --toggle" then
        calls, pane_zoomed = calls + 1, not pane_zoomed
      else
        other[#other + 1] = table.concat(argv, " ")
      end
      return
    end
    return saved[5](argv, ...)
  end
  local ok, err = pcall(function()
    vim.cmd "only | vsplit b.ml"
    local layout = vim.fn.winlayout()
    local function back(what)
      expect(
        #api.nvim_list_tabpages() == 1 and vim.deep_equal(vim.fn.winlayout(), layout),
        what .. ": the layout did not come back"
      )
    end
    press(super "f", 200)
    expect(#wins() == 1 and pane_zoomed, ("Alt+F with splits: %d panes, pane zoomed %s"):format(#wins(), pane_zoomed))
    press(super "f", 200)
    expect(calls == 2 and not pane_zoomed, "second Alt+F left the pane zoomed")
    back "second Alt+F"
    -- The pane zoomed from herdr itself: Alt+F unzooms it, no split zoom.
    pane_zoomed = true
    press(super "f", 200)
    expect(not pane_zoomed, "Alt+F left herdr's own zoom on")
    back "Alt+F from herdr's zoom"
    -- Space z: the split alone, the pane untouched; Alt+F goes back.
    press(" z", 300)
    expect(#wins() == 1 and calls == 3, ("Space z: %d panes, %d pane zooms"):format(#wins(), calls))
    press(super "f", 200)
    expect(calls == 3, "Alt+F from Space z's zoom zoomed the pane")
    back "Alt+F from Space z"
    -- One editor beside the tree: Alt+F zooms the editor (the tree hides)
    -- and the herdr pane; the second Alt+F brings both back.
    vim.cmd "only"
    press(super "b", 400)
    expect(tree_win(), "no tree")
    vim.cmd "wincmd l"
    local with_tree = vim.fn.winlayout()
    press(super "f", 200)
    expect(
      #wins() == 1 and not tree_win() and pane_zoomed and calls == 4,
      ("Alt+F beside the tree: %d panes, pane zoomed %s"):format(#wins(), pane_zoomed)
    )
    press(super "f", 200)
    expect(not pane_zoomed and calls == 5, "beside the tree: the second Alt+F left the pane zoomed")
    expect(
      #api.nvim_list_tabpages() == 1 and vim.deep_equal(vim.fn.winlayout(), with_tree),
      "beside the tree: the tree and editor did not come back"
    )
    require("nvim-tree.api").tree.close()
    -- One pane: the herdr pane zooms, as before.
    vim.cmd "only"
    press(super "f", 200)
    expect(pane_zoomed and calls == 6 and #api.nvim_list_tabpages() == 1, "one pane: Alt+F did not zoom the pane alone")
    press(super "f", 200)
    expect(not pane_zoomed and calls == 7, "one pane: the second Alt+F did not unzoom")
    expect(#other == 0, "other herdr calls: " .. table.concat(other, "; "))
  end)
  util.in_mux, util.in_herdr, util.in_tmux, panes.mux_zoomed, vim.system = unpack(saved)
  vim.cmd "silent! tabonly | only"
  expect(ok, err)
end)

check("Alt+= / Alt+- widen / narrow a split, Alt+Shift+= / Alt+Shift+- make it taller / shorter", function()
  vim.cmd "only | vsplit b.ml"
  local win, w = api.nvim_get_current_win(), api.nvim_win_get_width(0)
  press(super "=")
  expect(api.nvim_win_get_width(win) > w, "Alt+= left it " .. api.nvim_win_get_width(win) .. " wide, was " .. w)
  press(super "-")
  press(super "-")
  expect(api.nvim_win_get_width(win) < w, "Alt+- left it " .. api.nvim_win_get_width(win) .. " wide, was " .. w)
  vim.cmd "only | split b.ml"
  local h = api.nvim_win_get_height(0)
  -- Through herdr Alt+Shift+= arrives as <M-S-=>; Neovide sends <M-+>.
  press(super "S-=")
  expect(
    api.nvim_win_get_height(0) > h,
    "Alt+Shift+= (S-=) left it " .. api.nvim_win_get_height(0) .. " tall, was " .. h
  )
  press(super "_")
  press(super "S--")
  press(super "_")
  expect(api.nvim_win_get_height(0) < h, "Alt+Shift+- left it " .. api.nvim_win_get_height(0) .. " tall, was " .. h)
  press(super "+")
  press(super "+")
  press(super "+")
  expect(api.nvim_win_get_height(0) > h, "Alt+Shift+= (+) left it " .. api.nvim_win_get_height(0) .. " tall, was " .. h)
  local cmdheight = vim.o.cmdheight
  vim.cmd "only"
  expect(vim.o.cmdheight == cmdheight, "cmdheight changed")
end)

-- "zoom doesnt work to zoom in when tree. it says only one pane when tree is
-- clearly another panel" (2026-11-27): the tree counts as something beside
-- the editor, so one editor beside it zooms; the tree itself never does.
check("Space z / Alt+F beside the tree zoom the editor alone and bring the tree back", function()
  vim.cmd "only"
  vim.cmd "edit! b.ml"
  press(super "b", 400)
  if not tree_win() then
    press(super "b", 400)
  end
  expect(tree_win(), "no tree")
  press("<C-l>", 200)
  expect(not tree_focused(), "focus stayed in the tree")
  local file = api.nvim_get_current_win()
  api.nvim_win_set_cursor(file, { 5, 4 })
  local layout, view = vim.fn.winlayout(), vim.fn.winsaveview()
  local echo, said = api.nvim_echo, {}
  api.nvim_echo = function(chunks, ...)
    said[#said + 1] = chunks[1] and chunks[1][1] or ""
    return echo(chunks, ...)
  end
  local ok, err = pcall(function()
    for _, key in ipairs { " z", super "f" } do
      press(key, 300)
      expect(
        #api.nvim_list_tabpages() == 2 and #wins() == 1 and name_of(wins()[1]) == "b.ml",
        ("%s beside the tree: %d tabs, %d panes"):format(key, #api.nvim_list_tabpages(), #wins())
      )
      press(key, 300)
      expect(
        #api.nvim_list_tabpages() == 1 and vim.deep_equal(vim.fn.winlayout(), layout),
        key .. ": the tree and file did not come back"
      )
      expect(
        api.nvim_get_current_win() == file and vim.deep_equal(vim.fn.winsaveview(), view),
        key .. ": focus, cursor or view moved"
      )
    end
    expect(#said == 0, "zooming said: " .. table.concat(said, "; "))
    api.nvim_set_current_win(tree_win())
    press(" z", 300)
    expect(#api.nvim_list_tabpages() == 1, "the tree zoomed")
    expect(said[#said] == "The tree never zooms", "from the tree: " .. tostring(said[#said]))
    require("nvim-tree.api").tree.close()
    vim.cmd "only"
    press(" z", 300)
    expect(#api.nvim_list_tabpages() == 1, "one pane zoomed")
    expect(said[#said] == "Only one pane: nothing to zoom", "one pane: " .. tostring(said[#said]))
  end)
  api.nvim_echo = echo
  vim.cmd "silent! tabonly"
  expect(ok, err)
end)

check("Alt+J flips the split direction", function()
  vim.cmd "vsplit b.ml"
  expect(vim.fn.winlayout()[1] == "row", "setup")
  press(super "j", 200)
  expect(vim.fn.winlayout()[1] == "col", "did not flip to stacked")
  press(super "j", 200)
  expect(vim.fn.winlayout()[1] == "row", "did not flip back")
end)

check("Alt+Shift+J/K move the line (Normal, Insert, Visual)", function()
  vim.cmd "edit! a.ml"
  local l1, l2 = vim.fn.getline(1), vim.fn.getline(2)
  vim.fn.cursor(1, 1)
  press(super "S-j")
  expect(vim.fn.getline(2) == l1, "Normal: line did not move down")
  press(super "S-k")
  expect(vim.fn.getline(1) == l1, "Normal: line did not move up")
  press "i"
  press(super "S-j")
  expect(vim.fn.getline(2) == l1 and mode() == "i", "Insert: did not move or left Insert")
  press "<Esc>"
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  press "V"
  press(super "S-j")
  expect(vim.fn.getline(2) == l1, "Visual: did not move")
  vim.cmd "edit! a.ml"
  expect(vim.fn.getline(2) == l2, "reload")
end)

check("Tabs: Ctrl+Tab, Alt+1..9, Alt+T, Alt+Shift+T, from a terminal too", function()
  vim.cmd "edit b.ml | edit README.md"
  vim.cmd "buffer a.ml"
  press "<C-Tab>"
  local after = name_of(0)
  expect(after ~= "a.ml", "Ctrl+Tab did not switch")
  press "<C-S-Tab>"
  expect(name_of(0) == "a.ml", "Ctrl+Shift+Tab did not come back")
  press(super "2")
  expect(name_of(0) == "b.ml", "Alt+2 shows " .. name_of(0))
  press(super "9")
  expect(name_of(0) == "README.md", "Alt+9 shows " .. name_of(0))
  local term = editor_and_terminal()
  api.nvim_set_current_win(term)
  vim.cmd "startinsert"
  wait(100)
  press "<C-Tab>"
  expect(not is_term(api.nvim_get_current_win()), "Ctrl+Tab in a terminal switched the terminal pane")
  local closed = name_of(0)
  press(super "w", 200)
  press(super "S-t", 200)
  expect(name_of(0) == closed, "Alt+Shift+T reopened " .. name_of(0) .. ", not " .. closed)
  local n = #vim.fn.getbufinfo { buflisted = 1 }
  press(super "t", 200)
  expect(#vim.fn.getbufinfo { buflisted = 1 } == n + 1, "Alt+T made no new tab")
end)

check("Terminals stay out of the tab bar", function()
  editor_and_terminal()
  for _, b in ipairs(vim.fn.getbufinfo { buflisted = 1 }) do
    expect(vim.bo[b.bufnr].buftype ~= "terminal", "a terminal is listed as a tab")
  end
end)

check("Find: Alt+P, Alt+Shift+P, Alt+Shift+F open one picker; Esc closes it", function()
  for _, k in ipairs { super "p", super "S-p", super "S-f" } do
    press(k, 500)
    expect(picker_active(), k .. " opened no picker")
    expect(floats() <= 1, k .. " opened " .. floats() .. " floats")
    press("<Esc>", 200)
    expect(not picker_active(), "Esc did not close the picker")
  end
  press("i", 50)
  press(super "p", 500)
  expect(picker_active(), "Alt+P from Insert opened no picker")
  press("<Esc>", 200)
end)

check("Alt+B toggles the tree from any mode", function()
  press "i"
  press(super "b", 300)
  expect(require("nvim-tree.api").tree.is_visible(), "Alt+B from Insert did not open the tree")
  press(super "b", 300)
  expect(not require("nvim-tree.api").tree.is_visible(), "Alt+B did not close the tree")
end)

check("Alt+/ toggles a comment; Esc clears the search highlight", function()
  vim.cmd "edit! a.ml"
  local l1 = vim.fn.getline(1)
  vim.fn.cursor(1, 1)
  press(super "/")
  expect(vim.fn.getline(1) ~= l1, "no comment added")
  press(super "/")
  expect(vim.fn.getline(1) == l1, "comment not removed")
  vim.cmd "edit! a.ml"
  vim.fn.setreg("/", "let")
  vim.o.hlsearch = true
  vim.v.hlsearch = 1
  press "<Esc>"
  expect(vim.v.hlsearch == 0, "highlight still on")
end)

check("Alt+S saves; :W is :w", function()
  vim.cmd "edit! c.ml"
  api.nvim_buf_set_lines(0, 0, -1, false, { "let x = 1" })
  press(super "s", 400)
  expect(not vim.bo.modified, "Alt+S did not save")
  api.nvim_buf_set_lines(0, 0, -1, false, { "let y = 2" })
  vim.cmd "W"
  wait(300)
  expect(not vim.bo.modified, ":W did not save")
end)

check("Zoom keys (Ctrl+= / Ctrl+- / Ctrl+0) change the font scale; paste key pastes", function()
  local s = vim.g.neovide_scale_factor
  press "<C-=>"
  expect(vim.g.neovide_scale_factor > s, "Ctrl+= did not zoom in")
  press "<C-->"
  press "<C-->"
  expect(vim.g.neovide_scale_factor < s, "Ctrl+- did not zoom out")
  press "<C-0>"
  expect(math.abs(vim.g.neovide_scale_factor - vim.g.default_scale) < 1e-9, "Ctrl+0 did not reset")
  vim.cmd "enew"
  vim.fn.setreg("+", "pasted-text")
  press "i"
  press(super "v")
  press "<Esc>"
  expect(vim.fn.getline(1):find "pasted%-text", "Alt+V did not paste: " .. vim.fn.getline(1))
end)

check("OCaml: <leader>oi switches .ml/.mli; ocp-indent indents; format on save", function()
  vim.cmd "edit! a.ml"
  press " oi"
  expect(name_of(0) == "a.mli", "shows " .. name_of(0))
  press " oi"
  expect(name_of(0) == "a.ml", "did not switch back")
  expect(vim.bo.indentexpr:find "ocaml", "indentexpr is " .. vim.bo.indentexpr)
  vim.cmd "edit! fmt.ml"
  api.nvim_buf_set_lines(0, 0, -1, false, { "let   f x=x+1" })
  vim.cmd "write"
  wait(300)
  expect(vim.fn.getline(1) == "let f x = x + 1", "formatted to '" .. vim.fn.getline(1) .. "'")
end)

-- Files under proj, made fresh: path → lines.
local function make_files(files)
  for path, lines in pairs(files) do
    vim.fn.mkdir(vim.fs.dirname(proj .. "/" .. path), "p")
    vim.fn.writefile(lines, proj .. "/" .. path)
  end
end

-- `key` pressed in each case's first file lands on its second (paths under proj).
local function lands(key, cases)
  for _, case in ipairs(cases) do
    vim.cmd("edit! " .. case[1])
    press(key)
    local at = vim.fs.relpath(proj, api.nvim_buf_get_name(0)) or api.nvim_buf_get_name(0)
    expect(at == case[2], key .. " in " .. case[1] .. " went to " .. at)
  end
end

check("OCaml: <leader>ot jumps between a module and its test file, in each test layout", function()
  make_files {
    ["lib/feed.ml"] = { "let x = 1" },
    ["lib/feed.mli"] = { "val x : int" },
    ["test/feed_test.ml"] = { "let y = 2" },
    ["lib/book.ml"] = { "let x = 1" },
    ["test/test_book.ml"] = { "let y = 2" },
    ["lib/lonely.ml"] = { "let x = 1" },
    -- ocaml-drills: the test beside its module.
    ["units/u001_clock.ml"] = { "let x = 1" },
    ["units/u001_clock_test.ml"] = { "let y = 2" },
    -- royalecode: test/<dir>/ mirrors src/<dir>/.
    ["src/server/analysis.ml"] = { "let x = 1" },
    ["test/server/analysis_test.ml"] = { "let y = 2" },
    -- Iron (mini-iron): common/foo_unit_tests.ml beside common/foo.ml.
    ["common/serializer.ml"] = { "let x = 1" },
    ["common/serializer_unit_tests.ml"] = { "let y = 2" },
    ["lib/ledger.ml"] = { "let x = 1" },
    ["tests/ledger_test.ml"] = { "let y = 2" },
  }
  lands(" ot", {
    { "lib/feed.ml", "test/feed_test.ml" },
    { "lib/feed.mli", "test/feed_test.ml" },
    { "test/feed_test.ml", "lib/feed.ml" },
    { "lib/book.ml", "test/test_book.ml" },
    { "test/test_book.ml", "lib/book.ml" },
    { "lib/lonely.ml", "lib/lonely.ml" },
    { "units/u001_clock.ml", "units/u001_clock_test.ml" },
    { "units/u001_clock_test.ml", "units/u001_clock.ml" },
    { "src/server/analysis.ml", "test/server/analysis_test.ml" },
    { "test/server/analysis_test.ml", "src/server/analysis.ml" },
    { "common/serializer.ml", "common/serializer_unit_tests.ml" },
    { "common/serializer_unit_tests.ml", "common/serializer.ml" },
    { "lib/ledger.ml", "tests/ledger_test.ml" },
    { "tests/ledger_test.ml", "lib/ledger.ml" },
  })
end)

-- "space o i should go from test to mli its very annoying its not the
-- default" (2026-11-22): it stopped at "No quote_test.mli".
check("OCaml: <leader>oi in a test file goes to its module's .mli, else its .ml", function()
  make_files {
    ["lib/quote.ml"] = { "let x = 1" },
    ["lib/quote.mli"] = { "val x : int" },
    ["test/quote_test.ml"] = { "let y = 2" },
    ["lib/fill.ml"] = { "let x = 1" },
    ["test/test_fill.ml"] = { "let y = 2" },
    ["lib/order.ml"] = { "let x = 1" },
    ["lib/order.mli"] = { "val x : int" },
    ["test/order_test.ml"] = { "let y = 2" },
    ["test/order_test.mli"] = { "" },
    ["units/u002_pace.ml"] = { "let x = 1" },
    ["units/u002_pace.mli"] = { "val x : int" },
    ["units/u002_pace_test.ml"] = { "let y = 2" },
    ["test/server/route_test.ml"] = { "let y = 2" },
    ["src/server/route.ml"] = { "let x = 1" },
  }
  lands(" oi", {
    { "test/quote_test.ml", "lib/quote.mli" },
    { "test/test_fill.ml", "lib/fill.ml" },
    { "test/order_test.ml", "test/order_test.mli" },
    { "units/u002_pace_test.ml", "units/u002_pace.mli" },
    { "test/server/route_test.ml", "src/server/route.ml" },
    { "lib/fill.ml", "lib/fill.ml" },
  })
end)

check("OCaml: :w re-indents (Jane Street) where .ocamlformat says disable", function()
  vim.cmd "edit! noformat/indent_me.ml"
  vim.cmd "write"
  wait(300)
  expect(vim.fn.getline(2) == "  item * 2) [ 1; 2; 3 ]", "line 2 is '" .. vim.fn.getline(2) .. "'")
  expect(vim.fn.getline(1) == "let prices = List.map (fun item ->", "line 1 reflowed: " .. vim.fn.getline(1))
end)

-- Without ocp-indent the bundled indenter re-indents a line when `let` is
-- typed at its start, the wrong way; each OCaml file drops that trigger,
-- also when another file is opened straight after it (a session restore).
check("OCaml without ocp-indent: typing let never re-indents, in every file opened together", function()
  local tools = require "tools"
  local find = tools.find
  tools.find = function(name)
    return name ~= "ocp-indent" and find(name) or nil
  end
  local ok, err = pcall(function()
    make_files { ["noocp/one.ml"] = { "let x = 1" }, ["noocp/two.ml"] = { "let y = 2" } }
    vim.cmd "silent! edit! noocp/one.ml"
    local one = api.nvim_get_current_buf()
    vim.cmd "silent! edit! noocp/two.ml"
    local two = api.nvim_get_current_buf()
    wait(200)
    for _, b in ipairs { one, two } do
      local keys = "," .. vim.bo[b].indentkeys .. ","
      local file = vim.fs.basename(api.nvim_buf_get_name(b))
      expect(not keys:find(",0=let,", 1, true), file .. " still re-indents on let: " .. vim.bo[b].indentkeys)
    end
  end)
  tools.find = find
  if not ok then
    error(err, 0)
  end
end)

check("OCaml: the ruler sits where ocamlformat wraps, and only in OCaml files", function()
  for dir, conf in pairs { wide = { "profile = default", "margin = 110" }, plain = { "profile = default" } } do
    vim.fn.mkdir(proj .. "/" .. dir, "p")
    vim.fn.writefile(conf, proj .. "/" .. dir .. "/.ocamlformat")
    vim.fn.writefile({ "let x = 1" }, proj .. "/" .. dir .. "/x.ml")
  end
  for _, case in ipairs {
    { "noformat/indent_me.ml", "" },
    { "wide/x.ml", "110" },
    { "plain/x.ml", "80" },
    { "a.ml", "90" },
    { "README.md", "" },
  } do
    vim.cmd("edit! " .. case[1])
    expect(vim.wo.colorcolumn == case[2], case[1] .. " has the ruler at '" .. vim.wo.colorcolumn .. "'")
  end
  expect(api.nvim_get_hl(0, { name = "ColorColumn" }).bg, "ColorColumn has no fill, so the ruler is invisible")
end)

check("gd goes to a definition; K shows the type", function()
  vim.cmd "edit! b.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  wait(800)
  vim.fn.search "helper"
  press("gd", 1200)
  expect(vim.fn.line "." == 1, "gd went to line " .. vim.fn.line ".")
  vim.fn.search "helper"
  press("K", 1500)
  expect(floats() >= 1, "K showed nothing")
  press("<Esc>", 100)
end)

check("F5 runs a Python file in a terminal pane", function()
  vim.cmd "edit! hello.py"
  press("<F5>", 1200)
  local term = win_of(is_term)
  expect(term, "no terminal pane")
  local text = table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(term), 0, -1, false), "\n")
  expect(text:find "hello from python", "output: " .. text:sub(1, 80))
end)

local function word_marks()
  return vim.tbl_filter(function(m)
    return m.group == "WordOccurrence"
  end, vim.fn.getmatches())
end

check("Double-click selects the word and marks its other occurrences", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 5)
  require("words").select_word()
  wait(100)
  expect(mode() == "v", "not in Visual: " .. mode())
  expect(#word_marks() == 1, "no occurrence marks")
  press "<Esc>"
  expect(#word_marks() == 0, "marks stayed after the selection ended")
end)

-- ── The other keys ────────────────────────────────────────────────────────

local function close_floats()
  for _, w in ipairs(api.nvim_list_wins()) do
    local cfg = api.nvim_win_get_config(w)
    if cfg.relative ~= "" and cfg.focusable ~= false and not cfg.hide then
      pcall(api.nvim_win_close, w, true)
    end
  end
end

check("Leader find keys each open one picker; Esc closes it", function()
  for _, k in ipairs { "ff", "fg", "fb", "fr", "fh", "fk", "fd" } do
    press(" " .. k, 600)
    expect(picker_active(), "<leader>" .. k .. " opened no picker")
    press("<Esc>", 200)
    expect(not picker_active(), "Esc did not close <leader>" .. k)
  end
end)

check("<leader>d shows the line's problems in one float", function()
  vim.cmd "edit! a.ml"
  local ns = api.nvim_create_namespace "test-diagnostic"
  vim.diagnostic.set(
    ns,
    0,
    { { lnum = 0, col = 0, message = "test problem", severity = vim.diagnostic.severity.WARN } }
  )
  vim.fn.cursor(1, 1)
  local before = floats()
  press(" d", 300)
  local opened = floats() - before
  close_floats()
  vim.diagnostic.reset(ns)
  expect(opened == 1, "floats opened: " .. opened)
end)

check("A long problem message fits beside the code, never off screen", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  local ns = api.nvim_create_namespace "test-long-diagnostic"
  local long = ("This expression has type string but an expression was expected of type int "):rep(4)
  vim.diagnostic.set(ns, 0, { { lnum = 0, col = 0, message = long .. "\nsecond line" } })
  wait(150)
  local width = 0
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, -1, { 0, 0 }, { 0, -1 }, { details = true })) do
    for _, chunk in ipairs(mark[4].virt_text or {}) do
      width = width + vim.fn.strdisplaywidth(chunk[1])
    end
  end
  local info = vim.fn.getwininfo(api.nvim_get_current_win())[1]
  local used = info.textoff + vim.fn.strdisplaywidth(vim.fn.getline(1)) + width
  vim.diagnostic.reset(ns)
  expect(width > 0, "no message shown")
  expect(used <= info.width, ("message needs %d columns, window has %d"):format(used, info.width))
end)

check("Visual < and > indent and keep the selection", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  press("Vj>", 150)
  expect(mode() == "V", "selection lost after >: " .. mode())
  expect(vim.fn.getline(1):match "^%s+let" and vim.fn.getline(2):match "^%s+let", "not indented")
  press("<lt>", 150)
  expect(mode() == "V", "selection lost after <: " .. mode())
  expect(vim.fn.getline(1):match "^let", "not indented back")
  press "<Esc>"
  vim.cmd "edit! a.ml"
end)

check("Completion: Tab picks, Enter takes it; Enter alone is a new line", function()
  vim.cmd "enew"
  api.nvim_buf_set_lines(0, 0, -1, false, { "foobar foobaz", "" })
  vim.fn.cursor(2, 1)
  press("ifoo<C-x><C-n>", 250)
  expect(vim.fn.pumvisible() == 1, "no menu")
  press("<Tab>", 100)
  press("<CR>", 150)
  local l = vim.fn.getline(2)
  expect(l == "foobar" or l == "foobaz", "line 2 is '" .. l .. "'")
  expect(api.nvim_buf_line_count(0) == 2, "Enter on a chosen item also made a new line")
  press("<CR>", 150)
  expect(api.nvim_buf_line_count(0) == 3, "Enter did not make a new line")
  press "<Esc>"
end)

check("Completion pops up by itself with language-server items", function()
  vim.cmd "edit! c.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  wait(500)
  vim.fn.cursor(1, 1)
  press("olet z = List.ma", 1500)
  local shown = vim.fn.pumvisible() == 1
  local words = vim.tbl_map(function(item)
    return item.word
  end, vim.fn.complete_info({ "items" }).items or {})
  press "<Esc>"
  vim.cmd "edit! c.ml"
  expect(shown, "no menu popped up")
  expect(vim.tbl_contains(words, "map"), "items: " .. table.concat(vim.list_slice(words, 1, 6), ", "))
end)

check("Ctrl+PageDown / Ctrl+PageUp switch tabs", function()
  vim.cmd "edit! a.ml"
  vim.cmd "edit! b.ml"
  press("<C-PageUp>", 150)
  expect(name_of(0) == "a.ml", "Ctrl+PageUp shows " .. name_of(0))
  press("<C-PageDown>", 150)
  expect(name_of(0) == "b.ml", "Ctrl+PageDown shows " .. name_of(0))
end)

check("Copy and cut keys fill the clipboard (a private one in tests)", function()
  expect(vim.g.clipboard and vim.g.clipboard.name == "test-memory", "test clipboard not active")
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  press(super "c", 150)
  expect(vim.fn.getreg "+" == vim.fn.getline(1) .. "\n", "Alt+C copied '" .. vim.fn.getreg "+" .. "'")
  press("viw" .. super "x", 150)
  expect(vim.fn.getreg "+" == "let", "Alt+X cut '" .. vim.fn.getreg "+" .. "'")
  expect(not vim.fn.getline(1):match "^let", "Alt+X left the text")
  vim.cmd "edit! a.ml"
end)

check("Alt/Cmd+click is a plain click, not a block selection", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  local pos = vim.fn.screenpos(0, 2, 5)
  local mod = require("util").is_macos and "D" or "A"
  api.nvim_input_mouse("left", "press", mod, 0, pos.row - 1, pos.col - 1)
  api.nvim_input_mouse("left", "release", mod, 0, pos.row - 1, pos.col - 1)
  wait(150)
  expect(mode() == "n", "mode after the click: " .. mode())
  expect(vim.fn.line "." == 2, "cursor on line " .. vim.fn.line ".")
end)

check("Tree keys: - goes up a folder, q closes the tree", function()
  press(super "b", 300)
  local explorer = require("nvim-tree.core").get_explorer()
  local root = explorer.absolute_path
  press("-", 300)
  local up = require("nvim-tree.core").get_explorer().absolute_path
  press("q", 200)
  local visible = require("nvim-tree.api").tree.is_visible()
  vim.cmd("cd " .. proj)
  require("nvim-tree.api").tree.change_root(proj)
  expect(up == vim.fs.dirname(root), "- went to " .. tostring(up))
  expect(not visible, "q left the tree open")
end)

-- Git in `dir`, with an author set here, so no global git config is needed.
local function git(dir, ...)
  local cmd = { "git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main", "-C", dir }
  return vim.system(vim.list_extend(cmd, { ... }), { text = true }):wait()
end

local function put(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ text }, path)
end

-- The tree's rows by name: the right-hand badge, its group, and the name's
-- own highlight groups (not the icon's).
local function tree_rows()
  local rows = {}
  local win = tree_win()
  if not win then
    return rows
  end
  local buf = api.nvim_win_get_buf(win)
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    local d = m[4]
    local line = api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1] or ""
    local name = line:match "(%S+)%s*$"
    if name then
      local row = rows[name] or { groups = {} }
      rows[name] = row
      if d.virt_text and d.virt_text[1][2] then
        row.badge, row.badge_group = d.virt_text[1][1], d.virt_text[1][2]
      elseif type(d.hl_group) == "string" and line:find(name, 1, true) == m[3] + 1 then
        table.insert(row.groups, d.hl_group)
      end
    end
  end
  return rows
end

-- The colour and weight a row's name ends up with, groups merged in order.
local function name_look(row)
  local look = {}
  for _, group in ipairs(row and row.groups or {}) do
    look = vim.tbl_extend("force", look, api.nvim_get_hl(0, { name = group, link = false }))
  end
  return look
end

-- Polls the tree (100 ms steps, up to `ms`) until `pred(rows)` holds.
local function tree_until(pred, ms)
  for _ = 1, (ms or 3000) / 100 do
    if pred(tree_rows()) then
      return true
    end
    wait(100)
  end
  return pred(tree_rows())
end

check("Tree git status: VS Code letters and colours for each state; open is bold only", function()
  local dir = vim.fs.dirname(proj) .. "/treegit"
  vim.fn.delete(dir, "rf")
  for _, f in ipairs {
    "edited.ml",
    "staged_edit.ml",
    "old.ml",
    "both.ml",
    "clean.ml",
    "gone/x.ml",
    "gone/y.ml",
    "work/w.ml",
  } do
    put(dir .. "/" .. f, "let x = 1")
  end
  put(dir .. "/.gitignore", "ign/")
  put(dir .. "/ign/junk.ml", "junk")
  git(dir, "init", "-q")
  git(dir, "add", ".")
  git(dir, "commit", "-qm", "one")
  -- both.ml: a merge conflict (UU).
  git(dir, "checkout", "-qb", "other")
  put(dir .. "/both.ml", "let x = 2")
  git(dir, "commit", "-qam", "other")
  git(dir, "checkout", "-q", "main")
  put(dir .. "/both.ml", "let x = 3")
  git(dir, "commit", "-qam", "main")
  git(dir, "merge", "-q", "other")
  put(dir .. "/edited.ml", "let x = 2")
  put(dir .. "/staged_edit.ml", "let x = 2")
  git(dir, "add", "staged_edit.ml")
  git(dir, "mv", "old.ml", "renamed.ml")
  put(dir .. "/untracked.ml", "new")
  put(dir .. "/intent.ml", "new")
  git(dir, "add", "-N", "intent.ml")
  put(dir .. "/staged_new.ml", "new")
  git(dir, "add", "staged_new.ml")
  vim.fn.delete(dir .. "/gone/x.ml")
  put(dir .. "/work/w.ml", "let x = 2")
  vim.cmd("cd " .. dir)
  vim.cmd "edit edited.ml"
  require("explorer").show()
  tree_until(function(rows)
    return rows["edited.ml"] and rows["edited.ml"].badge
  end)
  local rows = tree_rows()
  require("nvim-tree.api").tree.toggle_gitignore_filter()
  wait(300)
  local ignored = tree_rows()["ign"]
  require("nvim-tree.api").tree.toggle_gitignore_filter()
  vim.cmd("cd " .. proj)
  require("nvim-tree.api").tree.change_root(proj)
  local want = {
    ["untracked.ml"] = { "U", "ExplorerGitUntracked" },
    ["intent.ml"] = { "A", "ExplorerGitAdded" }, -- git add -N
    ["staged_new.ml"] = { "A", "ExplorerGitAdded" },
    ["edited.ml"] = { "M", "ExplorerGitModified" },
    ["staged_edit.ml"] = { "M", "ExplorerGitModified" },
    ["renamed.ml"] = { "R", "ExplorerGitRenamed" },
    ["both.ml"] = { "!", "ExplorerGitConflict" },
    ["gone"] = { "●", "ExplorerGitDeleted" }, -- a folder with a deleted file
    ["work"] = { "●", "ExplorerGitModified" }, -- a folder with an edited file
  }
  for name, w in pairs(want) do
    local row = rows[name]
    expect(row, name .. " not in the tree")
    expect(
      row.badge == w[1] and row.badge_group == w[2],
      ("%s badge %s %s"):format(name, tostring(row.badge), tostring(row.badge_group))
    )
    local fg = api.nvim_get_hl(0, { name = w[2], link = false }).fg
    expect(fg and name_look(row).fg == fg, name .. " name groups " .. table.concat(row.groups, ","))
  end
  expect(rows["clean.ml"] and not rows["clean.ml"].badge, "clean.ml has a badge")
  expect(name_look(rows["edited.ml"]).bold, "the open file is not bold")
  expect(not api.nvim_get_hl(0, { name = "NvimTreeOpenedHL", link = false }).fg, "the open-file mark has a colour")
  expect(
    ignored and not ignored.badge and vim.tbl_contains(ignored.groups, "ExplorerGitIgnored"),
    "ignored folder: " .. vim.inspect(ignored)
  )
end)

check("Tree git status follows git init in an open folder, outside adds and commits, new files", function()
  local dir = vim.fs.dirname(proj) .. "/treeinit"
  vim.fn.delete(dir, "rf")
  put(dir .. "/main.ml", "let x = 1")
  vim.cmd("cd " .. dir)
  require("explorer").show()
  wait(600)
  git(dir, "init", "-q")
  git(dir, "add", "-N", "main.ml")
  local inited = tree_until(function(rows)
    return rows["main.ml"] and rows["main.ml"].badge == "A"
  end)
  git(dir, "add", "main.ml")
  git(dir, "commit", "-qm", "one")
  local committed = tree_until(function(rows)
    return rows["main.ml"] and not rows["main.ml"].badge
  end)
  put(dir .. "/new.ml", "let y = 2")
  local created = tree_until(function(rows)
    return rows["new.ml"] and rows["new.ml"].badge == "U"
  end)
  vim.cmd("cd " .. proj)
  require("nvim-tree.api").tree.change_root(proj)
  expect(inited, "no A on main.ml after git init + git add -N")
  expect(committed, "main.ml still marked after an outside commit")
  expect(created, "a file made outside shows no U")
end)

check("A message takes one line: three lines show as one with [+2]", function()
  press(':echo "one\\ntwo\\nthree"<CR>', 300)
  local cmd = cmd_win()
  expect(
    cmd and api.nvim_win_get_height(cmd) == 1,
    "command line is " .. (cmd and api.nvim_win_get_height(cmd) or "?") .. " rows"
  )
  for _, w in ipairs(api.nvim_list_wins()) do
    local ft = vim.bo[api.nvim_win_get_buf(w)].filetype
    if ft == "pager" or ft == "msg" then
      expect(api.nvim_win_get_config(w).hide, ft .. " window showed up")
    end
  end
end)

check("Sizing panes (Neovide zoom, tree open) leaves no empty rows under the status line", function()
  vim.cmd "only"
  local win = api.nvim_get_current_win()
  -- The zoom rescale asks a pane that fills the screen for a row less.
  require("panes").restore { [win] = { api.nvim_win_get_width(win), api.nvim_win_get_height(win) - 1 } }
  expect(vim.o.cmdheight == 0, "cmdheight is " .. vim.o.cmdheight .. " after sizing the pane")
end)

check(":w then :w a second apart saves twice and never opens or enters the message pager", function()
  local file = proj .. "/spam.ml"
  vim.fn.writefile({ "let x = 0" }, file)
  vim.cmd "edit! spam.ml"
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local trail = {}
  for i = 1, 3 do
    api.nvim_buf_set_lines(buf, 0, -1, false, { "let x = " .. i })
    press(":w<CR>", 1000)
    local cur = api.nvim_get_current_win()
    trail[#trail + 1] = ("%d: %s %s %s"):format(
      i,
      cur == win and "editor" or (vim.bo[api.nvim_win_get_buf(cur)].buftype .. " " .. vim.fn.bufname(api.nvim_win_get_buf(cur))),
      vim.fn.readfile(file)[1],
      vim.bo[buf].modified and "modified" or "saved"
    )
    if cur ~= win then
      api.nvim_set_current_win(win)
    end
  end
  local ui = require "vim._core.ui2"
  local pager = ui.wins and ui.wins.pager and api.nvim_win_is_valid(ui.wins.pager)
    and not api.nvim_win_get_config(ui.wins.pager).hide
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(file)
  expect(not pager, "the pager is open")
  local want = { "1: editor let x = 1 saved", "2: editor let x = 2 saved", "3: editor let x = 3 saved" }
  expect(vim.deep_equal(trail, want), table.concat(trail, "; "))
end)

check("A typo'd :w; :w] :w w :up' saves the file and makes no junk file; :w %.bak still writes a copy", function()
  local dir = proj .. "/typo"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "let x = 1" }, dir .. "/t.ml")
  vim.cmd("cd " .. dir)
  vim.cmd "edit! t.ml"
  local buf = api.nvim_get_current_buf()
  local junk, saved = {}, {}
  for i, typed in ipairs { "w;", "w]", "w w", "up'" } do
    api.nvim_buf_set_lines(buf, 0, -1, false, { "let x = " .. i })
    vim.cmd "messages clear"
    press(":" .. typed .. "<CR>", 300)
    local name = typed:match "[^%a ]+$" or "w"
    if vim.uv.fs_stat(dir .. "/" .. name) then
      junk[#junk + 1] = name
    end
    if vim.fn.readfile(dir .. "/t.ml")[1] ~= "let x = " .. i then
      saved[#saved + 1] = typed .. " did not save"
    end
    if not vim.fn.execute("messages"):find(":" .. typed .. " read as :", 1, true) then
      saved[#saved + 1] = typed .. " said nothing"
    end
  end
  press(":w %.bak<CR>", 300)
  local copy = vim.uv.fs_stat(dir .. "/t.ml.bak") ~= nil
  vim.cmd("cd " .. proj)
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(dir, "rf")
  expect(#junk == 0, "junk files made: " .. table.concat(junk, " "))
  expect(#saved == 0, table.concat(saved, "; "))
  expect(copy, ":w %.bak wrote no copy")
end)

check("Typed commands show in a centred box on the finder's row; long input wraps, all of it in view", function()
  local cols = vim.o.columns
  local function boxed(what)
    local w = cmd_win()
    expect(w, what .. ": no command line window")
    local cfg = api.nvim_win_get_config(w)
    local row = require("finder").window().row
    expect(row > 3, "the finder's row is " .. row)
    expect(
      cfg.relative == "editor" and cfg.row == row and not cfg.hide,
      what
        .. ": not on the finder's row: "
        .. vim.inspect {
          cfg.relative,
          cfg.row,
          cfg.hide,
        }
    )
    local mid = cfg.col + (cfg.width + 2) / 2
    expect(
      math.abs(mid - cols / 2) <= 2 and cfg.width < cols,
      what .. ": not centred, col " .. cfg.col .. " width " .. cfg.width
    )
    return w, cfg
  end
  local long = ("word "):rep(80)
  press(":echo '" .. long, 300)
  local w, cfg = boxed ":"
  local th = api.nvim_win_text_height(w, {}).all
  expect(
    th >= 3 and api.nvim_win_get_height(w) == th,
    "long input: " .. th .. " text rows in a " .. cfg.height .. "-row box"
  )
  expect(vim.o.cmdheight == 0, "the bottom line opened too")
  press("<C-u>e ", 100)
  press("<Tab>", 300)
  local info = vim.fn.cmdcomplete_info()
  expect(info.pum_visible == 1, "Tab completion opened no menu")
  w = boxed "Tab"
  expect(api.nvim_win_get_height(w) >= 1 + math.min(#info.matches, vim.o.pumheight), "the menu sits outside the box")
  press("<Esc>", 150)
  press("/greet", 200)
  boxed "/"
  press("<Esc>", 150)
  press(":echo 'seen at the bottom'<CR>", 300)
  w = cmd_win()
  cfg = api.nvim_win_get_config(w)
  expect(cfg.relative == "laststatus", "the message is not on the bottom line: " .. cfg.relative)
  expect(
    table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false)):find "seen at the bottom",
    "message not shown"
  )
  -- Every ui2 window is cut to the screen (Neovide does not cut floats).
  for _, x in ipairs(api.nvim_list_wins()) do
    local ft = vim.bo[api.nvim_win_get_buf(x)].filetype
    if ft == "cmd" or ft == "pager" or ft == "dialog" then
      expect(api.nvim_win_get_width(x) <= cols, ft .. " window is " .. api.nvim_win_get_width(x) .. " wide")
    end
  end
end)

check("Suggestions pop up as you type a command (:e shows files), inside the box, without changing the text", function()
  local function inside(what)
    local cfg, pum = api.nvim_win_get_config(cmd_win()), vim.fn.pum_getpos()
    expect(
      pum.row and pum.row > cfg.row and pum.row + pum.height <= cfg.row + 1 + cfg.height,
      what
        .. ": the menu (row "
        .. tostring(pum.row)
        .. ") is outside the box (rows "
        .. cfg.row
        .. "+"
        .. cfg.height
        .. ")"
    )
  end
  -- Typed in one burst, before the box has been drawn.
  press(":e ", 300)
  local info = vim.fn.cmdcomplete_info()
  expect(info.pum_visible == 1, ":e showed no suggestions until Tab")
  inside ":e "
  expect(vim.tbl_contains(info.matches or {}, "a.ml"), "a.ml is not suggested: " .. vim.inspect(info.matches))
  expect(vim.fn.getcmdline() == "e ", "typing changed the line to " .. vim.fn.getcmdline())
  press("a.", 300)
  info = vim.fn.cmdcomplete_info()
  expect(info.pum_visible == 1 and not vim.tbl_contains(info.matches, "b.ml"), "the list did not narrow as you type")
  inside ":e a."
  press("<Tab>", 200)
  expect(vim.fn.getcmdline():find "^e a%.ml", "Tab does not pick the first suggestion: " .. vim.fn.getcmdline())
  press("<Esc>", 150)
  -- Up still recalls the last command, as before.
  press(":echo 'from history'<CR>", 200)
  press(":<Up>", 200)
  expect(vim.fn.getcmdline() == "echo 'from history'", "Up gave " .. vim.fn.getcmdline())
  press("<Esc>", 150)
end)

-- ── Found by review (each was a real bug) ─────────────────────────────────

check("dune keys open a new pane; the .ml file stays in the editor", function()
  vim.cmd "edit! a.ml"
  local editor = api.nvim_get_current_win()
  press(" ob", 800)
  local term = win_of(is_term)
  expect(term, "no dune pane")
  expect(name_of(editor) == "a.ml", "the editor shows " .. name_of(editor))
  expect(api.nvim_win_get_buf(term) ~= api.nvim_win_get_buf(editor), "dune took over a.ml")
end)

check("Alt+B open then closed: no error", function()
  vim.v.errmsg = ""
  press(super "b", 300)
  press(super "b", 300)
  expect(vim.v.errmsg == "", vim.v.errmsg)
end)

check("F5 leaves the file in Normal mode, with focus", function()
  vim.cmd "edit! hello.py"
  local editor = api.nvim_get_current_win()
  press("<F5>", 1200)
  expect(api.nvim_get_current_win() == editor, "focus moved")
  expect(mode() == "n", "mode is " .. mode())
end)

check("A file opened where a terminal was gets numbers and signs back", function()
  local term = editor_and_terminal()
  api.nvim_set_current_win(term)
  vim.cmd "stopinsert"
  vim.cmd "edit b.ml"
  expect(
    vim.wo.number and vim.wo.signcolumn ~= "no",
    "number " .. tostring(vim.wo.number) .. ", signs " .. vim.wo.signcolumn
  )
end)

check("Alt+P from a terminal opens the file in the editor pane", function()
  local term = editor_and_terminal()
  expect(api.nvim_get_current_win() == term, "terminal not focused")
  press(super "p", 600)
  expect(picker_active(), "no picker")
  local target = MiniPick.get_picker_state().windows.target
  press("<Esc>", 200)
  expect(not is_term(target), "the picker would open the file in the terminal")
end)

check("Mouse moves and stray keys after an operator change nothing", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  local line = vim.fn.getline(1)
  -- c, a mouse move, w: changes the word, as cw does.
  api.nvim_input "c"
  api.nvim_input_mouse("move", "", "", 0, 5, 5)
  api.nvim_input "w<Esc>"
  wait(200)
  expect(vim.fn.getline(1) == line:gsub("^let", "", 1), "c + mouse move + w gave '" .. vim.fn.getline(1) .. "'")
  vim.cmd "edit! a.ml"
  local tick = vim.b.changedtick
  press("d" .. super "y", 200)
  expect(mode() == "n", "mode is " .. mode())
  expect(vim.b.changedtick == tick, "d + a stray key changed the file")
end)

check("Alt+C then Alt+V in Normal pastes the whole line above", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(2, 3)
  local second, count = vim.fn.getline(2), vim.fn.line "$"
  press(super "c", 150)
  press(super "v", 200)
  expect(vim.fn.line "$" == count + 1, "line count " .. vim.fn.line "$")
  expect(
    vim.fn.getline(2) == second and vim.fn.getline(3) == second,
    "lines: " .. vim.fn.getline(2) .. " / " .. vim.fn.getline(3)
  )
  vim.cmd "edit! a.ml"
end)

-- Friction 2026-10-27 (N1, N2): pasting over a word swapped the clipboard for
-- that word, so the second paste put back the old word.
check("Paste over a selection twice: both get the copied text (Alt+V, p)", function()
  for _, key in ipairs { super "v", "p" } do
    vim.cmd "enew!"
    api.nvim_buf_set_lines(0, 0, -1, false, { "one two three" })
    vim.fn.setreg("+", "XY", "v")
    vim.fn.cursor(1, 1)
    press("viw" .. key, 150)
    press("wviw" .. key, 150)
    local name = key == "p" and "p" or "Alt+V"
    expect(vim.fn.getline(1) == "XY XY three", name .. " twice made: " .. vim.fn.getline(1))
    expect(vim.fn.getreg "+" == "XY", name .. " left the clipboard as '" .. vim.fn.getreg "+" .. "'")
  end
  vim.cmd "enew!"
end)

check("Changing text (c, s) keeps the copied text on the clipboard", function()
  vim.cmd "enew!"
  api.nvim_buf_set_lines(0, 0, -1, false, { "keep one two three" })
  vim.fn.cursor(1, 1)
  press("viw" .. super "c", 150)
  for _, keys in ipairs { "wciwA<Esc>", "w2sB<Esc>", "wvecC<Esc>", "0CD<Esc>" } do
    press(keys, 150)
    expect(vim.fn.getreg "+" == "keep", keys .. " left the clipboard as '" .. vim.fn.getreg "+" .. "'")
  end
  expect(vim.fn.getline(1) == "D", "the changes made: " .. vim.fn.getline(1))
  -- Typing over a snippet field (Select mode).
  api.nvim_buf_set_lines(0, 0, -1, false, { "keep one" })
  press("wviw<C-g>E<Esc>", 150)
  expect(vim.fn.getline(1) == "keep E", "typing over the selection made: " .. vim.fn.getline(1))
  expect(vim.fn.getreg "+" == "keep", "Select mode left the clipboard as '" .. vim.fn.getreg "+" .. "'")
  vim.snippet.expand "f(${1:arg}, ${2:other})"
  press("F", 150)
  press("<Tab>", 150)
  press("G<Esc>", 200)
  expect(vim.fn.getline(1):find "f%(F, G%)", "snippet fields made: " .. vim.fn.getline(1))
  expect(vim.fn.getreg "+" == "keep", "a snippet field left the clipboard as '" .. vim.fn.getreg "+" .. "'")
  api.nvim_buf_set_lines(0, 0, -1, false, { "keep one" })
  press('w"aciwZ<Esc>', 150)
  expect(vim.fn.getreg "a" == "one", '"aciw filled register a with ' .. vim.fn.getreg "a")
  press("u", 150)
  vim.fn.cursor(1, 1)
  press("dw", 150)
  expect(vim.fn.getreg "+" == "keep ", "dw no longer cuts: clipboard '" .. vim.fn.getreg "+" .. "'")
  vim.cmd "enew!"
end)

check("A file opened inside a project does not replace its session", function()
  -- This window never opened proj as a project (reset() only cd's there).
  local sdir = vim.fn.stdpath "state" .. "/sessions"
  for _, f in ipairs(vim.fn.glob(sdir .. "/*", false, true)) do
    os.remove(f)
  end
  vim.cmd "edit! a.ml"
  require("projects").save()
  local written = vim.fn.glob(sdir .. "/*", false, true)
  expect(#written == 0, "a session was written: " .. table.concat(written, ", "))
end)

check("A project's session is saved under its own name and comes back", function()
  local dir = proj .. "/sub-c"
  vim.fn.mkdir(dir, "p")
  vim.fn.mkdir(proj .. "/sub-a", "p") -- the other folder it visits
  vim.fn.writefile({ "let z = 0" }, dir .. "/z.ml")
  local projects = require "projects"
  projects.open_folder(dir)
  wait(300)
  vim.cmd "edit z.ml"
  projects.save()
  local session = session_file(dir)
  expect(vim.uv.fs_stat(session), "no session at " .. session)
  -- Open another folder, then come back: z.ml is open again.
  projects.open_folder(proj .. "/sub-a")
  wait(300)
  projects.open_folder(dir)
  wait(300)
  expect(vim.fn.bufnr(dir .. "/z.ml") ~= -1, "z.ml did not come back")
end)

check("A zoom is not saved as a tab; no files left = no session", function()
  local dir = proj .. "/sub-d"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "let d = 0" }, dir .. "/d.ml")
  local projects = require "projects"
  projects.open_folder(dir)
  wait(300)
  vim.cmd "edit d.ml"
  vim.cmd "vsplit"
  press(super "f", 200)
  expect(#api.nvim_list_tabpages() == 2, "zoom made no tab")
  projects.save()
  local session = session_file(dir)
  local text = table.concat(vim.fn.readfile(session), "\n")
  expect(not text:find "tabnew", "the zoom tab was saved")
  vim.cmd "silent! tabonly"
  vim.cmd "silent! only"
  vim.cmd "enew"
  pcall(api.nvim_buf_delete, vim.fn.bufnr(dir .. "/d.ml"), { force = true })
  projects.save()
  expect(not vim.uv.fs_stat(session), "the session stayed with no files open")
end)

check("The opam switch the shell has active wins over the default one", function()
  local fake = proj .. "/fake-switch"
  vim.fn.mkdir(fake .. "/bin", "p")
  local saved_path, saved_prefix = vim.env.PATH, vim.env.OPAM_SWITCH_PREFIX
  vim.env.OPAM_SWITCH_PREFIX = fake
  vim.env.PATH = saved_path .. ":" .. fake .. "/bin"
  require("tools").setup_path()
  local first = vim.split(vim.env.PATH, ":")[1]
  vim.env.PATH, vim.env.OPAM_SWITCH_PREFIX = saved_path, saved_prefix
  expect(first == fake .. "/bin", "first on PATH: " .. first)
end)

check("The status line shows the git branch, also in a git worktree", function()
  local repo = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
  vim.cmd("cd " .. vim.fn.fnameescape(repo))
  wait(100)
  local line = require("statusline").render()
  vim.cmd("cd " .. proj)
  local head = vim.trim(vim.fn.system { "git", "-C", repo, "branch", "--show-current" })
  if head == "" then -- detached: the status line shows the short commit
    head = vim.trim(vim.fn.system { "git", "-C", repo, "rev-parse", "--short", "HEAD" })
  end
  expect(head ~= "" and line:find(head, 1, true), "branch '" .. head .. "' not in: " .. line)
end)

-- ── Found by the second review ────────────────────────────────────────────

check("Tree with no editor left: a file opens beside it, the tree keeps its width", function()
  local term = editor_and_terminal()
  api.nvim_set_current_win(editor_win())
  vim.cmd "close"
  press(super "b", 400)
  local tree = api.nvim_get_current_win()
  local width = api.nvim_win_get_width(tree)
  vim.fn.search "b\\.ml"
  press("<CR>", 400)
  local editor = win_of(function(w)
    return name_of(w) == "b.ml"
  end)
  expect(editor, "b.ml did not open in a pane")
  expect(api.nvim_win_get_width(tree) == width, "tree went from " .. width .. " to " .. api.nvim_win_get_width(tree))
  expect(api.nvim_win_get_width(editor) >= 40, "the new pane is " .. api.nvim_win_get_width(editor) .. " wide")
  expect(is_term(term), "the terminal pane changed")
end)

check("Reopen while a terminal is zoomed never puts the file in the terminal's pane", function()
  vim.cmd "edit! a.ml"
  vim.cmd "edit! b.ml"
  press(super "w", 200) -- closes b.ml: something to reopen
  local term = editor_and_terminal()
  press(super "f", 300)
  press(super "S-t", 300)
  press(super "f", 300)
  expect(api.nvim_win_is_valid(term) and is_term(term), "the terminal pane now shows " .. name_of(term))
end)

check("Alt+W moves on to tabs a session listed but has not loaded yet", function()
  vim.cmd "edit! a.ml"
  vim.cmd "badd b.ml"
  vim.cmd "badd c.ml"
  press(super "w", 200)
  local first = name_of(0)
  press(super "w", 200)
  local second = name_of(0)
  expect(first ~= "" and second ~= "", "showed an empty tab: '" .. first .. "', '" .. second .. "'")
end)

check("Linked fills survive in the flat look: snippet fields, tree row band, overlay diff", function()
  -- (Glass has no cursor-line band on purpose: the cursor marks the row.)
  local look = require("theme").look
  vim.cmd "Look flat"
  local lost = {}
  for _, name in ipairs { "SnippetTabstop", "NvimTreeCursorLine", "MiniDiffOverAdd" } do
    if api.nvim_get_hl(0, { name = name, link = false }).bg == nil then
      lost[#lost + 1] = name
    end
  end
  vim.cmd("Look " .. look)
  expect(#lost == 0, "lost their fill: " .. table.concat(lost, ", "))
end)

check("The tree's current row has the list fill in both looks, focused only", function()
  local look = require("theme").look
  local bad = {}
  for _, l in ipairs { "glass", "flat" } do
    vim.cmd("Look " .. l)
    local row = api.nvim_get_hl(0, { name = "NvimTreeCursorLine", link = false }).bg
    for _, other in ipairs { "PmenuSel", "MiniPickMatchCurrent" } do
      local bg = api.nvim_get_hl(0, { name = other, link = false }).bg
      if row == nil or row ~= bg then
        bad[#bad + 1] = ("%s: tree row %s, %s %s"):format(l, tostring(row), other, tostring(bg))
      end
    end
  end
  press(super "b", 400)
  local tree = api.nvim_get_current_win()
  press("<C-l>", 200)
  local ns = api.nvim_get_hl_ns { winid = tree }
  -- (An empty group in a namespace draws nothing; link = false would read
  -- through to the global one.)
  if ns == 0 or next(api.nvim_get_hl(ns, { name = "NvimTreeCursorLine" })) ~= nil then
    bad[#bad + 1] = "the unfocused tree still shows its row fill"
  end
  vim.cmd("Look " .. look)
  expect(#bad == 0, table.concat(bad, "; "))
end)

check("Terminal colours are Omarchy's 16 (dim text stays readable)", function()
  local p = require("theme").palette
  expect(
    vim.g.terminal_color_8 == (p.muted or vim.g.terminal_color_8),
    "colour 8 is " .. tostring(vim.g.terminal_color_8)
  )
  if p.bright_red then
    expect(vim.g.terminal_color_9 == p.bright_red, "colour 9 is " .. tostring(vim.g.terminal_color_9))
  end
end)

check("Double-click on a space marks nothing", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 4) -- the space after "let"
  require("words").select_word()
  wait(100)
  local marks = word_marks()
  press "<Esc>"
  expect(#marks == 0, "marked " .. #marks)
end)

-- ── Found by the third review ─────────────────────────────────────────────

-- Start another Neovim (headless, same scratch world) and return what `lua`
-- writes, half a second after startup.
local function other_nvim(cwd, args, lua)
  local cmd = { "nvim", "--headless" }
  vim.list_extend(cmd, args)
  vim.list_extend(cmd, {
    "+lua vim.defer_fn(function() io.stdout:write(" .. lua .. ") vim.cmd('qa!') end, 600)",
  })
  local result = vim.system(cmd, { cwd = cwd, text = true }):wait(10000)
  return vim.trim(result.stdout or "")
end

check("`nvim folder` opens that folder as this window's project", function()
  vim.fn.mkdir(proj .. "/sub-a", "p")
  local dir = vim.uv.fs_realpath(proj .. "/sub-a")
  local got = other_nvim(proj, { dir }, "tostring(require('projects').current()) .. ' ' .. vim.fn.getcwd()")
  expect(got == dir .. " " .. dir, "got: " .. got)
end)

check("A bare start in a project's subfolder opens the project's root", function()
  -- proj has a dune-project; sub-a is a folder inside it.
  vim.fn.mkdir(proj .. "/sub-a", "p")
  local got = other_nvim(proj .. "/sub-a", {}, "tostring(require('projects').current())")
  expect(got == vim.uv.fs_realpath(proj), "got: " .. got)
end)

check("A plain `nvim file` owns no project", function()
  local got = other_nvim(proj, { "a.ml" }, "tostring(require('projects').current())")
  expect(got == "nil", "got: " .. got)
end)

check("A bare start reopens the project a window last had, not the one it left", function()
  -- 2026-11-15: bare starts kept reopening ISErepo. Switching away saves the
  -- folder being left, so its session was the newest file, while the folder
  -- switched to saved nothing (no file open) or never got to save (killed).
  local a, b = proj .. "/last-a", proj .. "/last-b"
  for _, dir in ipairs { a, b } do
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "let x = 0" }, dir .. "/x.ml")
  end
  a, b = vim.uv.fs_realpath(a), vim.uv.fs_realpath(b)
  -- Open `from` with a file, switch to `to`, then end the window with `quit`.
  local function switch(from, to, quit)
    return string.format(
      "(function() local P = require('projects') P.open_folder(%q) vim.cmd.edit('x.ml') "
        .. "P.open_folder(%q) %s return '' end)()",
      from,
      to,
      quit
    )
  end
  -- As Neovide windows: the checks run inside tmux, where no project is
  -- reopened or recorded.
  local as_neovide = { "--cmd", "let g:neovide = v:true" }
  local function bare_start()
    return other_nvim("/", as_neovide, "tostring(require('projects').current())")
  end
  other_nvim("/", as_neovide, switch(a, b, ""))
  local after_quit = bare_start()
  other_nvim("/", as_neovide, switch(b, a, "vim.uv.kill(vim.fn.getpid(), 'sigkill')"))
  local after_kill = bare_start()
  expect(after_quit == b, "after a switch to last-b and a quit, a bare start opened " .. after_quit)
  expect(after_kill == a, "after a switch to last-a and a kill, a bare start opened " .. after_kill)
end)

check("With only an image copied, p pastes no binary and says one line; y and p still use the clipboard", function()
  -- 2026-11-13: a screenshot alone on the clipboard; Neovim's own provider
  -- ran `wl-paste` with no type and `p` pasted the PNG's bytes. Another
  -- Neovim gets the desktop provider, faked: a made-up display and stub
  -- wl-copy / wl-paste over a file, never the real clipboard.
  local dir = proj .. "/clipstub"
  vim.fn.mkdir(dir .. "/rt", "p")
  vim.fn.writefile({
    "#!/bin/sh",
    "want=",
    "while [ $# -gt 0 ]; do case $1 in -t|--type) want=$2; shift ;; esac; shift; done",
    'mime=$(cat "$CLIPSTUB/mime")',
    'case $want in text|text/*) case $mime in text/*) ;; *) echo "No suitable type of content copied" >&2; exit 1 ;; esac ;; esac',
    'cat "$CLIPSTUB/data"',
  }, dir .. "/wl-paste")
  vim.fn.writefile({
    "#!/bin/sh",
    'echo "$*" >> "$CLIPSTUB/copy-args"',
    "mime=text/plain",
    "while [ $# -gt 0 ]; do case $1 in -t|--type) mime=$2; shift ;; esac; shift; done",
    'cat > "$CLIPSTUB/data"; echo "$mime" > "$CLIPSTUB/mime"',
  }, dir .. "/wl-copy")
  vim.fn.setfperm(dir .. "/wl-paste", "rwx------")
  vim.fn.setfperm(dir .. "/wl-copy", "rwx------")
  local data = assert(io.open(dir .. "/data", "wb"))
  data:write "\137PNG\r\n\26\n\0\0\0\rIHDR\0\0\1\0"
  data:close()
  vim.fn.writefile({ "image/png" }, dir .. "/mime")
  vim.fn.writefile({
    "vim.defer_fn(function()",
    "  local api, out = vim.api, {}",
    "  local function lines()",
    "    return (table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '|'):gsub('[%z\\1-\\31\\127-\\255]', '?'))",
    "  end",
    "  vim.cmd 'enew'",
    "  api.nvim_buf_set_lines(0, 0, -1, false, { 'line one' })",
    "  vim.cmd 'messages clear'",
    "  local ok, err = pcall(vim.cmd, 'normal p')",
    "  out.image = lines()",
    "  out.said = vim.trim(vim.fn.execute 'messages' .. '\\n' .. (ok and '' or tostring(err):gsub('^.-(E%d+)', '%1')))",
    "  vim.cmd 'normal yy'",
    "  vim.wait(300)",
    "  vim.cmd 'normal p'",
    "  out.text = lines()",
    "  io.stdout:write(vim.json.encode(out))",
    "  vim.cmd 'qa!'",
    "end, 600)",
  }, dir .. "/paste.lua")
  local result = vim
    .system({ "nvim", "--headless", "+luafile " .. dir .. "/paste.lua" }, {
      cwd = proj,
      text = true,
      env = {
        PATH = dir .. ":" .. vim.env.PATH,
        WAYLAND_DISPLAY = "nvim-test-no-display",
        XDG_RUNTIME_DIR = dir .. "/rt",
        CLIPSTUB = dir,
      },
    })
    :wait(10000)
  local ok, got = pcall(vim.json.decode, result.stdout or "")
  local copied = vim.fn.filereadable(dir .. "/copy-args") == 1
      and table.concat(vim.fn.readfile(dir .. "/copy-args"), ";")
    or ""
  vim.fn.delete(dir, "rf")
  expect(ok, "no answer: " .. tostring(result.stdout) .. tostring(result.stderr))
  expect(got.image == "line one", "p with an image copied gave: " .. vim.inspect(got.image))
  expect(#vim.split(got.said, "\n") <= 1, "said: " .. got.said)
  expect(got.text == "line one|line one", "yy then p gave: " .. vim.inspect(got.text))
  expect(copied == "--type text/plain", "wl-copy ran with: " .. copied)
end)

check("Tree - moves only the tree's root; the window keeps its folder", function()
  local cwd = vim.fn.getcwd()
  press(super "b", 300)
  press("-", 300)
  local after = vim.fn.getcwd()
  press("q", 200)
  require("nvim-tree.api").tree.change_root(proj)
  expect(after == cwd, "folder changed to " .. after)
end)

check("F5 after swapping panes keeps the file and reuses the terminal", function()
  vim.cmd "edit! hello.py"
  press("<F5>", 1200)
  -- The file moves into the pane F5 ran in (focus follows it).
  press(super "S-Right", 300)
  local file_win = win_of(function(w)
    return name_of(w) == "hello.py"
  end)
  expect(file_win, "hello.py is not in a pane before the second run")
  api.nvim_set_current_win(file_win)
  press("<F5>", 1200)
  expect(vim.fn.buflisted(vim.fn.bufnr "hello.py") == 1, "hello.py was closed")
  local terms = #vim.tbl_filter(is_term, wins())
  expect(terms == 1, terms .. " terminal panes")
  expect(
    win_of(function(w)
      return name_of(w) == "hello.py"
    end),
    "no pane shows hello.py"
  )
end)

check("Org files keep orgmode's own completion", function()
  vim.cmd "edit! README.org"
  wait(800)
  expect(not vim.bo.omnifunc:find "MiniCompletion", "omnifunc is " .. vim.bo.omnifunc)
end)

-- ── Found by the fourth review ────────────────────────────────────────────

check("Dune reuses its pane; q closes it while dune runs", function()
  vim.cmd "edit! a.ml"
  press(" ob", 800)
  press("<C-\\><C-n>", 100)
  vim.cmd "wincmd p"
  press(" ob", 800)
  local terms = #vim.tbl_filter(is_term, wins())
  expect(terms == 1, terms .. " dune panes")
  expect(mode() == "t", "dune pane not in terminal mode: " .. mode())
  press("q", 300)
  expect(#vim.tbl_filter(is_term, wins()) == 0, "q did not close the dune pane")
end)

check("A pane opened while zoomed lands in the layout, not the zoom", function()
  vim.cmd "edit! a.ml"
  vim.cmd "vsplit b.ml"
  press(super "f", 200)
  expect(#api.nvim_list_tabpages() == 2, "no zoom")
  press(super "CR", 400)
  expect(#api.nvim_list_tabpages() == 1, "still zoomed: the terminal went into the zoom tab")
  expect(#vim.tbl_filter(is_term, wins()) == 1, "no terminal in the layout")
end)

check("A zoom tab left alone (:tabonly) acts as a plain tab", function()
  vim.cmd "edit! a.ml"
  vim.cmd "vsplit b.ml"
  press(super "f", 200)
  vim.cmd "tabonly"
  press(super "CR", 400)
  expect(#vim.tbl_filter(is_term, wins()) == 1, "Alt+Return made no terminal")
end)

check("Unzoom from a page that is wiped when hidden gives no error", function()
  vim.cmd "edit! a.ml"
  vim.cmd "vsplit b.ml"
  press(super "f", 200)
  expect(#api.nvim_list_tabpages() == 2, "no zoom")
  -- A throwaway page (plugins open these): gone as soon as no pane shows it.
  vim.cmd "enew"
  vim.bo.bufhidden = "wipe"
  vim.v.errmsg = ""
  press(super "f", 200)
  expect(#api.nvim_list_tabpages() == 1, "still zoomed")
  expect(vim.v.errmsg == "", vim.v.errmsg)
  expect(vim.fn.expand "%:t" == "b.ml", "the pane shows " .. vim.fn.expand "%:t")
end)

check("Alt+O will not open a project another window has", function()
  local dir = proj .. "/sub-e"
  vim.fn.mkdir(dir, "p")
  local close_other = open_in_other_window(dir)
  local before = require("projects").current()
  require("projects").open_folder(dir)
  local after = require("projects").current()
  close_other()
  expect(after == before, "opened it anyway")
end)

check("Alt+Shift symbol keys do nothing (Alt+$ used to jump to the line end)", function()
  vim.cmd "edit! a.ml"
  vim.fn.cursor(1, 1)
  press(super "$", 150)
  expect(vim.fn.col "." == 1, "cursor moved to column " .. vim.fn.col ".")
end)

-- ── Divider hover ─────────────────────────────────────────────────────────

check("divider hover lights exactly the hovered line", function()
  vim.cmd "vsplit b.ml"
  vim.cmd "wincmd l"
  vim.cmd "belowright split README.md"
  -- left: a.ml (full height), right: b.ml over README.md
  local left = vim.fn.win_getid(1)
  local top_right = vim.fn.win_getid(2)
  local col = api.nvim_win_get_width(left) -- 0-based screen col of the divider
  local row = api.nvim_win_get_position(left)[1] + 2
  api.nvim_input_mouse("move", "", "", 0, row, col)
  wait(120)
  expect(lfc(left):find "vert:┃", "left pane's divider not heavy: " .. lfc(left))
  expect(lfc(top_right) == "", "top-right pane changed too")
  -- Horizontal line between b.ml and README.md.
  local hrow = api.nvim_win_get_position(top_right)[1] + api.nvim_win_get_height(top_right)
  api.nvim_input_mouse("move", "", "", 0, hrow, col + 5)
  wait(120)
  expect(lfc(top_right):find "horiz:━", "horizontal divider not heavy")
  expect(lfc(left) == "", "vertical divider stayed lit")
  -- Off every line: nothing lit.
  api.nvim_input_mouse("move", "", "", 0, row, 2)
  wait(120)
  expect(lfc(top_right) == "" and lfc(left) == "", "a line stayed lit")
end)

-- ── Tree layout and sort (the old config's, which the usage log could not see) ──

local function tree_row(pattern)
  for i, line in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(tree_win()), 0, -1, false)) do
    if line:find(pattern) then
      return i
    end
  end
end

check("Tree sort: gn / ga / gs keys and the clickable Sort row", function()
  press(super "b", 400)
  local win = tree_win()
  expect(win, "no tree")
  for _, lhs in ipairs { "gn", "ga", "gs" } do
    expect(vim.fn.maparg(lhs, "n", false, true).buffer == 1, lhs .. " is not a tree key")
  end
  local bar = api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  expect(
    bar:find("Sort", 1, true) and bar:find("Name (gn)", 1, true) and bar:find("Added (ga)", 1, true),
    "Sort row: '" .. bar .. "'"
  )
  -- A file made now is the newest: Added puts it above a.ml, Name below.
  local newest = proj .. "/zz_newest.ml"
  vim.fn.writefile({ "let z = 0" }, newest)
  local ok, err = pcall(function()
    press("R", 300)
    press("ga", 300)
    expect(require("explorer").sort == "added", "ga did not switch the sort")
    expect(tree_row "zz_newest" < tree_row "a%.ml", "Added: newest file not above a.ml")
    press("gn", 300)
    expect(require("explorer").sort == "name", "gn did not switch the sort")
    expect(tree_row "zz_newest" > tree_row "a%.ml", "Name: zz_newest not below a.ml")
    press("gs", 400)
    expect(picker_active() or floats() > 0, "gs opened no choice")
    press("<Esc>", 200)
  end)
  vim.fn.delete(newest)
  require("explorer").set_sort "name"
  expect(ok, err)
end)

check("Tree keys kept from the old tree: Tab preview, C-v / C-x split, f filter, E / W, D trash", function()
  press(super "b", 400)
  local missing = {}
  for _, lhs in ipairs { "<Tab>", "<C-V>", "<C-X>", "f", "E", "W", "D" } do
    if vim.fn.maparg(lhs, "n", false, true).buffer ~= 1 then
      missing[#missing + 1] = lhs
    end
  end
  expect(#missing == 0, "not tree keys: " .. table.concat(missing, " "))
  vim.fn.search "b.ml"
  local n = #wins()
  press("<Tab>", 400)
  expect(vim.bo.filetype == "NvimTree", "Tab preview moved focus out of the tree")
  expect(#wins() == n, "Tab preview changed the panes")
end)

check("Tree spacing: two-cell gutter, folder arrows, sort row above the folder name", function()
  vim.fn.mkdir(proj .. "/sub", "p")
  vim.fn.writefile({ "x" }, proj .. "/sub/inner.ml")
  press(super "b", 400)
  local win = tree_win()
  expect(win, "no tree")
  local ok, err = pcall(function()
    press("R", 300)
    expect(vim.fn.getwininfo(win)[1].textoff >= 2, "no left gutter: textoff " .. vim.fn.getwininfo(win)[1].textoff)
    expect(vim.wo[win].winbar ~= "", "no Sort row above the tree")
    local rows = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
    local folder = rows[tree_row "sub$"] or ""
    local file = rows[tree_row "a%.ml$"] or ""
    -- A closed folder starts with its arrow; a file at the same level is
    -- padded by the arrow's width so the icons line up.
    expect(vim.fn.strdisplaywidth(folder:match "^(.-)sub$") >= 4, "folder row '" .. folder .. "' has no arrow + icon")
    expect(file:match "^%s", "file row '" .. file .. "' not padded under the arrows")
  end)
  vim.fn.delete(proj .. "/sub", "rf")
  expect(ok, err)
end)

check("Tree paste with nothing copied: one short line, clipboard text never read as paths", function()
  press(super "b", 400)
  vim.fn.setreg("+", "just some words\nnot a path")
  local before = floats()
  vim.cmd "messages clear"
  press("p", 300)
  local msgs = vim.split(vim.trim(vim.fn.execute "messages"), "\n", { trimempty = true })
  expect(floats() == before, "a popup appeared")
  expect(#msgs <= 1, #msgs .. " message lines")
  expect(not vim.uv.fs_stat(proj .. "/just some words"), "pasted clipboard text as a file")
end)

check("Flat look is at least as clear as the old opaque look", function()
  local look = require("theme").look
  vim.cmd "Look flat"
  local bg = api.nvim_get_hl(0, { name = "Normal" }).bg
  local dim = api.nvim_get_namespaces().focus_dim
  -- The old config's opaque look, measured 2026-10-23.
  local floor = {
    { 0, "Normal", 13.16 },
    { 0, "Comment", 5.70 },
    { 0, "LineNr", 1.87 },
    { 0, "NvimTreeNormal", 13.16 },
    { dim, "Normal", 4.68 },
    { dim, "Comment", 2.56 },
  }
  local low = {}
  for _, f in ipairs(floor) do
    local hl = api.nvim_get_hl(f[1], { name = f[2], link = false })
    local fg = hl.fg or api.nvim_get_hl(f[1], { name = "Normal", link = false }).fg
    local r = contrast(fg, bg)
    if r < f[3] then
      low[#low + 1] = string.format("%s%s %.2f < %.2f", f[1] == 0 and "" or "dim ", f[2], r, f[3])
    end
  end
  vim.cmd("Look " .. look)
  expect(#low == 0, table.concat(low, "; "))
end)

-- ── Kept from the old config (2026-10-23 keep list) ──

check("Diagnostics: text at every line end, not redrawn while typing", function()
  local cfg = vim.diagnostic.config()
  expect(
    type(cfg.virtual_text) == "table" and not cfg.virtual_text.current_line,
    "virtual text only on the cursor line"
  )
  expect(cfg.update_in_insert == false, "diagnostics update in Insert")
end)

check("Markdown always wraps at word boundaries, also a file with a pipe table", function()
  local plain, tabled = proj .. "/prose.md", proj .. "/table.md"
  vim.fn.writefile({ "# Notes", "", "Some prose." }, plain)
  vim.fn.writefile({ "# Table", "", "| a | b |", "|---|---|", "| 1 | 2 |" }, tabled)
  local got = {}
  for _, f in ipairs { plain, tabled } do
    vim.cmd("edit " .. f)
    got[#got + 1] = { vim.wo.wrap, vim.wo.linebreak, vim.wo.breakindent }
  end
  vim.cmd "bwipeout! | bwipeout!"
  vim.fn.delete(plain)
  vim.fn.delete(tabled)
  for i, g in ipairs(got) do
    expect(
      g[1] and g[2] and g[3],
      (i == 1 and "prose" or "table") .. " file: wrap/linebreak/breakindent = " .. vim.inspect(g)
    )
  end
end)

check("Neovide: the cursor glides in Insert too (0.05 s)", function()
  expect(vim.g.neovide_cursor_animate_in_insert_mode == true, "no glide in Insert")
  expect(vim.g.neovide_cursor_animation_length == 0.05, "glide is " .. tostring(vim.g.neovide_cursor_animation_length))
end)

check("Mac: Cmd keys reach Neovim and nvm's node is on PATH (old Mac branch)", function()
  local cfg = vim.fn.stdpath "config"
  local gui = table.concat(vim.fn.readfile(cfg .. "/lua/gui.lua"), "\n")
  local tools = table.concat(vim.fn.readfile(cfg .. "/lua/tools.lua"), "\n")
  expect(
    gui:find "if is_macos then%s+[^\n]*\n[^\n]*neovide_input_use_logo = true",
    "gui.lua sets no neovide_input_use_logo on macOS"
  )
  expect(tools:find("nvm/alias/default", 1, true), "tools.lua has no nvm PATH on macOS")
end)

check("Status line: the mode as coloured text (no block) and WakaTime's time today", function()
  local saved = package.loaded.wakatime
  package.loaded.wakatime = {
    statusline = function()
      return "1 hr 20 mins"
    end,
  }
  local line = require("statusline").render()
  package.loaded.wakatime = saved
  expect(line:find("%#StatusLineModeNormal#NORMAL", 1, true), "no NORMAL mode text: " .. line)
  local hl = api.nvim_get_hl(0, { name = "StatusLineModeNormal", link = false })
  expect(hl.fg and not hl.bg and not hl.reverse, "the mode is a filled block")
  expect(line:find("1h 20m", 1, true), "no WakaTime time: " .. line)
end)

check("OCaml keywords get tree-sitter colours; a dead query link counts as missing", function()
  local file = proj .. "/colour.ml"
  vim.fn.writefile({ "let x = 1 (* note *)" }, file)
  vim.cmd("edit " .. file)
  vim.treesitter.get_parser(0):parse(true)
  local caps = vim.treesitter.get_captures_at_pos(0, 0, 0)
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  expect(#caps > 0, "`let` has no tree-sitter capture (highlight queries not loaded)")
  -- The 2026-10-25 data-folder rename left the query links dead.
  local link = vim.fn.stdpath "data" .. "/site/queries/ocaml"
  local target = vim.uv.fs_readlink(link)
  expect(target, "queries/ocaml is not a link")
  vim.uv.fs_unlink(link)
  vim.uv.fs_symlink(proj .. "/no-such-folder", link)
  local missing = require("plugins").missing_parsers()
  vim.uv.fs_unlink(link)
  vim.uv.fs_symlink(target, link)
  expect(vim.tbl_contains(missing, "ocaml"), "dead ocaml query link not seen as missing")
end)

check("OCaml comments show in the comment colour on every line, never in plain text", function()
  -- Friction 2026-10-28: with the highlight queries gone, comments took the
  -- plain text colour and blended into the code.
  local file = proj .. "/comments.ml"
  vim.fn.writefile({
    "(** A doc comment that runs",
    "   onto a second line with [code]. *)",
    "let x = 1 (* a trailing note *)",
  }, file)
  vim.cmd("edit " .. file)
  vim.treesitter.get_parser(0):parse(true)
  -- The colour drawn at a spot: the last (highest) tree-sitter or language
  -- server group that sets one.
  local function fg_at(row, col)
    local pos = vim.inspect_pos(0, row, col)
    local fg, names = nil, {}
    for _, items in ipairs { pos.treesitter, pos.semantic_tokens } do
      for _, item in ipairs(items) do
        local name = item.hl_group or (item.opts and item.opts.hl_group)
        names[#names + 1] = name
        local hl = api.nvim_get_hl(0, { name = name, link = false })
        fg = hl.fg or fg
      end
    end
    return fg, table.concat(names, ",")
  end
  local spots = {
    { 0, 6, "doc comment" },
    { 1, 8, "its second line" },
    { 1, 28, "[code] in it" },
    { 2, 14, "trailing note" },
  }
  local seen = {}
  for _, spot in ipairs(spots) do
    seen[#seen + 1] = { spot[3], fg_at(spot[1], spot[2]) }
  end
  local let_fg = fg_at(2, 0)
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  local comment = api.nvim_get_hl(0, { name = "Comment", link = false })
  local text = api.nvim_get_hl(0, { name = "Normal", link = false }).fg
  expect(comment.fg and comment.fg ~= text, "Comment has the plain text colour")
  for _, s in ipairs(seen) do
    expect(s[2] == comment.fg, string.format("%s is not in the comment colour (groups: %s)", s[1], s[3]))
  end
  expect(let_fg and let_fg ~= comment.fg, "`let` is drawn in the comment colour")
end)

check("TODO / FIXME in comments are coloured words, never filled blocks", function()
  local file = proj .. "/todo.ml"
  vim.fn.writefile({ "(* TODO: one *)", "(* FIXME: two *)", 'let s = "TODO not a comment"' }, file)
  vim.cmd("edit " .. file)
  -- mini.hipatterns colours after a debounce; wait for it (up to 3 s on a
  -- busy machine) rather than a fixed time. One pass colours every line.
  local groups = {}
  for _ = 1, 30 do
    wait(100)
    for _, m in ipairs(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local g = m[4].hl_group
      if type(g) == "string" and g:find "^TodoText" then
        groups[#groups + 1] = m[2] .. ":" .. g
      end
    end
    if #groups > 0 then
      break
    end
  end
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  local joined = table.concat(groups, " ")
  expect(joined:find("0:TodoTextTodo", 1, true), "TODO not coloured: " .. joined)
  expect(joined:find("1:TodoTextFix", 1, true), "FIXME not coloured: " .. joined)
  expect(not joined:find("2:", 1, true), "TODO inside a string was coloured")
  for _, g in ipairs { "TodoTextTodo", "TodoTextFix", "TodoTextWarn", "TodoTextNote" } do
    local hl = api.nvim_get_hl(0, { name = g, link = false })
    expect(hl.fg and not hl.bg and not hl.reverse, g .. " is a filled block")
  end
end)

check("A '%' in a file or branch name shows as typed in the title row and status line", function()
  -- A "%" starts a status line item: unescaped, "50%done.txt" threw E539.
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/.git", "p")
  vim.fn.writefile({ "ref: refs/heads/fix-100%-done" }, dir .. "/.git/HEAD")
  vim.cmd.cd(dir)
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/50%done.txt"))
  local ok_title, title = pcall(api.nvim_eval_statusline, require("focus").title(), { winid = 0, use_winbar = true })
  local ok_status, status = pcall(api.nvim_eval_statusline, require("statusline").render(), { winid = 0 })
  vim.cmd "bwipeout!"
  vim.cmd.cd(proj)
  vim.fn.delete(dir, "rf")
  expect(ok_title and title.str:find("50%done.txt", 1, true), "title row: " .. vim.inspect(title))
  expect(ok_status and status.str:find("fix-100%-done", 1, true), "status line: " .. vim.inspect(status))
end)

check("A '%' in the folder's name shows as typed in the tree's status line", function()
  -- With the tree focused the status line shows the folder's path; a "%" in
  -- it started a status line item, and "50%done" threw E539.
  local dir = vim.fn.tempname() .. "-50%done"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "x" }, dir .. "/f.txt")
  vim.cmd.cd(vim.fn.fnameescape(dir))
  require("nvim-tree.api").tree.open()
  wait(300)
  local in_tree = vim.bo.filetype == "NvimTree"
  local ok, status = pcall(api.nvim_eval_statusline, require("statusline").render(), { winid = 0 })
  reset()
  vim.fn.delete(dir, "rf")
  expect(in_tree, "the tree did not take focus")
  expect(ok and status.str:find("50%done", 1, true), "status line: " .. vim.inspect(status))
end)

check("TODO in a comment is coloured even before the background syntax parse", function()
  -- Tree-sitter parses in the background; on a busy machine mini.hipatterns
  -- looked first, found no comment, and left TODO plain until the next edit
  -- (the 2026-11-05 nightly merge failed the check above this way). Setting
  -- the filetype starts the highlighter, and nothing here yields, so the
  -- parse has not run when the TODO highlighter decides each word's colour.
  vim.cmd "enew"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "(* TODO: one *)", 'let s = "TODO not a comment"' })
  vim.bo[buf].filetype = "ocaml"
  local group = MiniHipatterns.config.highlighters.todo.group
  local in_comment = group(buf, "TODO", { line = 1, from_col = 4 })
  local in_string = group(buf, "TODO", { line = 2, from_col = 10 })
  vim.cmd "bwipeout!"
  expect(in_comment == "TodoTextTodo", "TODO in the comment got " .. tostring(in_comment))
  expect(in_string == nil, "TODO inside a string got " .. tostring(in_string))
end)

check("TODO is coloured in a file tree-sitter cannot read", function()
  -- With no parser (a .txt note, a filetype with none installed) tree-sitter
  -- cannot tell comments from the rest, so every TODO is coloured. Neovim 0.12's
  -- get_parser returns nil instead of throwing, and a pcall test of it left
  -- every such TODO plain.
  vim.cmd "enew"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "TODO: buy milk" })
  vim.bo[buf].filetype = "text"
  local got = MiniHipatterns.config.highlighters.todo.group(buf, "TODO", { line = 1, from_col = 1 })
  vim.cmd "bwipeout!"
  expect(got == "TodoTextTodo", "TODO in a text file got " .. tostring(got))
end)

check("Key hints pop up after a Space pause (mini.clue)", function()
  -- (The hint window itself waits inside getcharstr, which this runner's
  -- timers cannot see; this checks the trigger and its groups.)
  local m = vim.fn.maparg(" ", "n", false, true)
  expect(m.buffer == 1 and (m.desc or ""):find("Query keys", 1, true), "Space is not a hint trigger in this buffer")
  expect(MiniClue.config.window.delay <= 500, "hint delay " .. MiniClue.config.window.delay)
  local groups = {}
  for _, c in ipairs(MiniClue.config.clues) do
    groups[#groups + 1] = c.keys
  end
  expect(vim.tbl_contains(groups, "<Leader>f"), "no +Find group")
end)

check("Key hints pop up after Space in unlisted scratch buffers too (fe todo)", function()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(0, buf)
  vim.bo[buf].modifiable = false
  wait(200)
  local m = vim.fn.maparg(" ", "n", false, true)
  vim.cmd "bwipeout!"
  expect(m.buffer == 1 and (m.desc or ""):find("Query keys", 1, true), "Space is not a hint trigger in an unlisted buffer")
end)

check("Finder keys: C-x / C-v split, C-q sends the matches to quickfix", function()
  local maps = require("finder").load().config.mappings
  expect(maps.choose_in_split == "<C-x>", "split is " .. tostring(maps.choose_in_split))
  expect(maps.choose_in_vsplit == "<C-v>", "vsplit is " .. tostring(maps.choose_in_vsplit))
  expect(maps.mark ~= "<C-x>", "C-x still marks")
  vim.fn.setqflist({}, "r")
  press(" ff", 800)
  press("<C-q>", 400)
  expect(not MiniPick.is_picker_active(), "picker still open after C-q")
  expect(#vim.fn.getqflist() > 0, "quickfix list is empty")
  pcall(vim.cmd, "cclose")
end)

check("Tests never load WakaTime: no fake coding time, nothing written to the real home", function()
  wait(700) -- it would load 500 ms after the UI starts
  expect(vim.fn.exists ":WakaTimeToday" == 0, "vim-wakatime loaded with " .. tostring(vim.env.WAKATIME_HOME))
end)

check("A second OCaml snippet expands in the same buffer", function()
  local file = proj .. "/snip2.ml"
  vim.cmd("edit " .. file)
  press("imod_board ", 300)
  press("<Esc>", 100)
  press("Gorec_walk ", 300)
  press("<Esc>", 100)
  local got = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  expect(got:find("let rec walk", 1, true), "second snippet stayed as typed: " .. got)
end)

check("OCaml qc_ types the input type once for the generator and the printer", function()
  local file = proj .. "/snipqc.ml"
  vim.cmd("edit " .. file)
  press("iqc_rev_twice ", 300)
  press("string list", 200)
  press("<Tab>", 100)
  press("<Esc>", 100)
  local got = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  expect(got:find('let%test_unit "rev twice" =', 1, true), "qc_ header: " .. got)
  expect(got:find("[%quickcheck.generator: string list]", 1, true), "generator type: " .. got)
  expect(got:find("[%sexp_of: string list]", 1, true), "printer type not mirrored: " .. got)
end)

check("OCaml der expands to [@@deriving ...]; typing replaces the list", function()
  local file = proj .. "/snipder.ml"
  vim.cmd("edit " .. file)
  press("itype t = int der ", 300)
  press("<Esc>", 100)
  press("otype u = int<CR>der ", 300)
  press("sexp<Esc>", 100)
  press("olet der ", 300)
  press("= 1<Esc>", 100)
  press("otype_price ", 300)
  press("<Esc>", 100)
  press("o| Some der ", 300)
  press("-> ()<Esc>", 100)
  press("oand y = f der ", 300)
  press("<Esc>", 100)
  local got = api.nvim_buf_get_lines(0, 0, -1, false)
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  got = vim.tbl_map(vim.trim, got)
  expect(got[1] == "type t = int [@@deriving sexp, compare, equal]", "same line: " .. vim.inspect(got))
  expect(got[3] == "[@@deriving sexp]", "own line, typed over: " .. vim.inspect(got))
  expect(got[4] == "let der = 1", "der in code expanded: " .. vim.inspect(got))
  expect(got[5] == "type price = int [@@deriving sexp, compare, equal]", "type_price: " .. vim.inspect(got))
  expect(got[6] == "| Some der -> ()", "der in a match arm expanded: " .. vim.inspect(got))
  expect(got[7] == "and y = f der", "der after and expanded: " .. vim.inspect(got))
end)

check("Space o s lists the OCaml snippets; Enter types the trigger below", function()
  local file = proj .. "/snippick.ml"
  vim.cmd("edit " .. file)
  press(" os", 800)
  local active = MiniPick.is_picker_active()
  local items = active and MiniPick.get_picker_items() or {}
  local texts = vim.tbl_map(function(it)
    return it.text
  end, items)
  press("rec_walk", 300)
  press("<Tab>", 400)
  local state = MiniPick.get_picker_state()
  local preview = state and api.nvim_win_get_buf(state.windows.main)
  local shown = preview and table.concat(api.nvim_buf_get_lines(preview, 0, -1, false), "\n") or ""
  local preview_ft = preview and vim.bo[preview].filetype
  local preview_lsp = preview and #vim.lsp.get_clients { bufnr = preview } or 0
  press("<Tab>", 200)
  press("<CR>", 400)
  press("walk ", 300)
  press("<Esc>", 100)
  local got = vim.tbl_map(vim.trim, api.nvim_buf_get_lines(0, 0, -1, false))
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  expect(active, "Space o s opened no picker")
  expect(#items >= 9 and texts[1]:find("[@@deriving", 1, true), "items: " .. vim.inspect(texts))
  expect(vim.tbl_contains(got, "let rec walk arg ="), "Enter then walk gave: " .. vim.inspect(got))
  expect(shown:find("let rec walk", 1, true), "Tab preview showed: " .. shown)
  expect(preview_ft == "" and preview_lsp == 0, "preview ran OCaml setup: ft=" .. tostring(preview_ft) .. " lsp=" .. preview_lsp)
end)

check("OCaml snippets expand as you type; auto-brackets after a function", function()
  local file = proj .. "/snip.ml"
  vim.cmd("edit " .. file)
  press("imod_board ", 300)
  press("<Esc>", 100)
  local got = api.nvim_buf_get_lines(0, 0, -1, false)
  vim.cmd "bwipeout!"
  vim.fn.delete(file)
  expect(got[1] == "module Board = struct" and vim.trim(got[#got]) == "end", "mod_board gave: " .. vim.inspect(got))
  vim.cmd "enew"
  vim.bo.filetype = "python"
  api.nvim_buf_set_lines(0, 0, -1, false, { "print" })
  press("A", 100)
  require("snippets").auto_brackets { word = "print", kind = "Function" }
  local line, col = api.nvim_get_current_line(), api.nvim_win_get_cursor(0)[2]
  press("<Esc>", 100)
  vim.bo.filetype = "ocaml"
  api.nvim_buf_set_lines(0, 0, -1, false, { "List.map" })
  press("A", 100)
  require("snippets").auto_brackets { word = "map", kind = "Function" }
  local ocaml = api.nvim_get_current_line()
  press("<Esc>", 100)
  vim.cmd "bwipeout!"
  expect(line == "print()" and col == 6, "python: '" .. line .. "' cursor " .. col)
  expect(ocaml == "List.map", "OCaml got brackets: " .. ocaml)
end)

check("OCaml: typing (* opens a comment closed with *), not a stray )", function()
  vim.cmd "enew"
  vim.bo.filetype = "ocaml"
  press("i(*x<Esc>", 200)
  local comment = api.nvim_get_current_line()
  api.nvim_buf_set_lines(0, 0, -1, false, { "" })
  press("ia * b<Esc>", 200)
  local product = api.nvim_get_current_line()
  vim.cmd "bwipeout!"
  expect(comment == "(* x *)", "(* gave: '" .. comment .. "'")
  expect(product == "a * b", "a * b gave: '" .. product .. "'")
end)

check("Closing a tab shows the one to its right (Chrome), else the left", function()
  vim.cmd("edit " .. proj .. "/a.ml | edit " .. proj .. "/b.ml | edit " .. proj .. "/c.ml")
  vim.cmd("buffer " .. vim.fn.bufnr(proj .. "/b.ml"))
  press(super "w", 300)
  local after_middle = name_of(api.nvim_get_current_win())
  press(super "w", 300)
  local after_last = name_of(api.nvim_get_current_win())
  expect(after_middle == "c.ml", "closing b.ml showed " .. after_middle)
  expect(after_last == "a.ml", "closing the last tab showed " .. after_last)
end)

check("Format on save: only OCaml and Rust; other languages only on :Format", function()
  local lsp = require "lsp"
  local calls = {}
  local real = lsp.format
  lsp.format = function(buf)
    calls[#calls + 1] = vim.bo[buf].filetype
  end
  local ok, err = pcall(function()
    for _, f in ipairs { "fmt_save.ml", "fmt_save.rs", "fmt_save.lua", "fmt_save.py" } do
      vim.cmd("edit " .. proj .. "/" .. f)
      api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
      vim.cmd "silent write"
      vim.cmd "bwipeout!"
      vim.fn.delete(proj .. "/" .. f)
    end
  end)
  lsp.format = real
  expect(ok, err)
  table.sort(calls)
  expect(table.concat(calls, ",") == "ocaml,rust", "formatted on save: " .. table.concat(calls, ","))
end)

-- ── Tab bar (tabs.lua) ──

local function tabline()
  local r = api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true })
  return r.str, r.width
end

-- Cells the tabs themselves take (render() before the fill to the right),
-- measured past the window's width so an overflow shows.
local function tabs_width()
  local tabs = require("tabs").render():gsub("%%=.*$", "")
  return api.nvim_eval_statusline(tabs, { use_tabline = true, maxwidth = 1000 }).width
end

check("Tab bar: close button, error count per tab, right-click and x close", function()
  vim.cmd("edit " .. proj .. "/a.ml | edit " .. proj .. "/b.ml | edit " .. proj .. "/c.ml")
  local b = vim.fn.bufnr(proj .. "/b.ml")
  local ns = api.nvim_create_namespace "test-tab-errors"
  vim.diagnostic.set(ns, b, {
    { lnum = 0, col = 0, message = "one", severity = vim.diagnostic.severity.ERROR },
    { lnum = 1, col = 0, message = "two", severity = vim.diagnostic.severity.ERROR },
  })
  local raw = require("tabs").render()
  local text = tabline()
  vim.diagnostic.reset(ns, b)
  expect(text:find("b.ml ●2", 1, true), "no error count on b.ml: " .. text)
  expect(select(2, raw:gsub("Tabs_close", "")) == 3, "not one close button per tab: " .. text)
  _G.Tabs_click(b, 1, "r", "    ")
  wait(200)
  expect(not api.nvim_buf_is_valid(b) or not vim.bo[b].buflisted, "right-click did not close b.ml")
  local c = vim.fn.bufnr(proj .. "/c.ml")
  _G.Tabs_close(c, 1, "l", "    ")
  wait(200)
  expect(not api.nvim_buf_is_valid(c) or not vim.bo[c].buflisted, "x did not close c.ml")
  expect(
    name_of(api.nvim_get_current_win()) == "a.ml",
    "after closing, editor shows " .. name_of(api.nvim_get_current_win())
  )
end)

check("Tab bar: left click from the tree opens the tab in the editor pane", function()
  vim.cmd("edit " .. proj .. "/a.ml | edit " .. proj .. "/b.ml")
  local a = vim.fn.bufnr(proj .. "/a.ml")
  press(super "b", 400)
  _G.Tabs_click(a, 1, "l", "    ")
  wait(200)
  expect(vim.bo.filetype ~= "NvimTree", "the tree now shows a file")
  expect(name_of(api.nvim_get_current_win()) == "a.ml", "editor shows " .. name_of(api.nvim_get_current_win()))
end)

check("Tab bar: 14 tabs shrink like Chrome (current keeps its name), never wider than the window", function()
  local made = {}
  for i = 1, 14 do
    local f = ("%s/a_rather_long_module_name_%02d.ml"):format(proj, i)
    vim.fn.writefile({ "let x = " .. i }, f)
    made[#made + 1] = f
    vim.cmd("edit " .. f)
  end
  vim.cmd("edit " .. made[7])
  local text = tabline()
  local cap = require("tabs").fit.cap
  local used = tabs_width()
  for _, f in ipairs(made) do
    pcall(vim.cmd, "bwipeout! " .. vim.fn.bufnr(f))
    vim.fn.delete(f)
  end
  expect(cap < #"a_rather_long_module_name_01.ml", "tabs did not shrink (names up to " .. cap .. " cells)")
  expect(text:find("a_rather_long_module_name_07.ml", 1, true), "the current tab lost its name: " .. text)
  expect(used <= vim.o.columns, ("tabs take %d cells, window %d: %s"):format(used, vim.o.columns, text))
end)

-- Thomas's ten tabs of 2026-11-22, current first: fe-nvim's diff of
-- dune-project, the feature page, then bin/dune, bin/main.ml, lib/dune and
-- lib/hyperliquid.mli, each followed by its review page; two tabpages.
local function his_tabs()
  local feature = "janus/send-subscriptions"
  local function page(name)
    local b = api.nvim_create_buf(true, false)
    api.nvim_buf_set_name(b, name)
    vim.bo[b].buftype = "nofile"
    return b
  end
  local bufs = { page("fe://diff/" .. feature .. " -- dune-project"), page("fe://feature/" .. feature) }
  for _, file in ipairs { "bin/dune", "bin/main.ml", "lib/dune", "lib/hyperliquid.mli" } do
    bufs[#bufs + 1] = vim.fn.bufadd(proj .. "/" .. file)
    vim.bo[bufs[#bufs]].buflisted = true
    bufs[#bufs + 1] = page("fe://review/" .. feature .. " -- " .. file)
  end
  local a = api.nvim_get_current_buf()
  api.nvim_win_set_buf(0, bufs[1])
  api.nvim_buf_delete(a, { force = true })
  vim.cmd "tab split | tabprevious"
  return bufs
end

-- Thomas's bar of 2026-11-22, "why are the buffers like this when i have so
-- much real estate space": ten tabs (fe-nvim's review pages beside the files
-- they show), two tabpages, about 159 columns. Every other tab was an icon
-- with 90 cells empty, because one shrink step a few cells short of fitting
-- fell to icons only; and each review page's name cut to the same
-- "send-su…", from its feature in "fe://review/FEATURE -- bin/dune".
check("Tab bar: fe review pages and their files fill a 159-column bar with names, fit 77", function()
  local tabs = require "tabs"
  local bufs = his_tabs()
  local pages = { bufs[2], bufs[4], bufs[6], bufs[8], bufs[10] }
  local wide, wide_text, wide_names, narrow, narrow_text, narrow_names
  local ok, err = pcall(function()
    screen(159)
    wide, wide_text = tabs_width(), tabline()
    wide_names = vim.deepcopy(tabs.fit and tabs.fit.names or {})
    screen(77)
    narrow, narrow_text = tabs_width(), tabline()
    narrow_names = vim.deepcopy(tabs.fit and tabs.fit.names or {})
  end)
  screen(200)
  expect(ok, err)
  -- The tabpage counter " 1/2 " takes the last 5 cells.
  for _, name in ipairs { "main.ml", "lib/dune", "hyperliquid" } do
    expect(wide_text:find(name, 1, true), "no " .. name .. " at 159 columns: " .. wide_text)
  end
  expect(wide + 5 <= 159, ("tabs take %d + 5 cells of 159: %s"):format(wide, wide_text))
  expect(wide + 5 >= 0.9 * 159, ("tabs take only %d + 5 cells of 159: %s"):format(wide, wide_text))
  local seen = {}
  for _, b in ipairs(pages) do
    local name = wide_names[b]
    expect(name and name ~= "" and not seen[name], ("fe pages not told apart: %s"):format(vim.inspect(wide_names)))
    seen[name] = true
  end
  expect(narrow + 5 <= 77, ("tabs take %d + 5 cells of 77: %s"):format(narrow, narrow_text))
  -- Ten names do not fit in 77: the tabs next to the current one keep theirs.
  expect(
    narrow_names[bufs[2]] ~= "" and narrow_names[bufs[3]] ~= "",
    "no names next to the current tab at 77: " .. narrow_text
  )
end)

-- "ok but can u make the review ones different somehow so i can tell them
-- apart from the file" (2026-11-22): a review page and its file read the
-- same name ("bin/dune" twice) and differed only in the icon's colour.
check("Tab bar: a review page and its file differ past the icon, named and icons only", function()
  local tabs = require "tabs"
  local bufs = his_tabs()
  -- Each state on a pair: bin/main.ml and its review shown in splits,
  -- lib/dune unsaved (fe pages are 'buftype' nofile, never unsaved), the
  -- rest hidden.
  for _, b in ipairs { bufs[6], bufs[5] } do
    vim.cmd "rightbelow vsplit"
    api.nvim_win_set_buf(0, b)
    vim.cmd "wincmd p"
  end
  vim.fn.bufload(bufs[7])
  api.nvim_buf_set_lines(bufs[7], 0, 0, false, { "; changed" })
  -- One tab as drawn, less its icon (glyph and colour) and buffer numbers.
  local function bare(raw, buf)
    local s = raw:match("%%" .. buf .. "@v:lua%.Tabs_click@(.-)%%%d+@v:lua%.Tabs_click@")
      or raw:match("%%" .. buf .. "@v:lua%.Tabs_click@(.-)%%#TabsFill#%%=")
    s = (s or "")
      :gsub("%%#MiniIcons%a+#", "")
      :gsub("[\238\239][\128-\191][\128-\191]", "")
      :gsub("\243[\128-\191][\128-\191][\128-\191]", "")
    return (s:gsub("%%%d+@", "%%@"))
  end
  local same = {}
  local ok, err = pcall(function()
    for _, cols in ipairs { 159, 77 } do
      screen(cols)
      local raw = tabs.render()
      for i = 3, 9, 2 do
        local file, page = bare(raw, bufs[i]), bare(raw, bufs[i + 1])
        if file == page then
          same[#same + 1] = ("%d cols, %s %q"):format(cols, vim.fn.bufname(bufs[i]):match "[^/]+/[^/]+$", file)
        end
      end
    end
  end)
  screen(200)
  vim.cmd "only"
  expect(ok, err)
  expect(#same == 0, "review page drawn as its file but for the icon: " .. table.concat(same, "; "))
end)

check("Reopen puts a closed tab back in its place (Chrome)", function()
  vim.cmd("edit " .. proj .. "/a.ml | edit " .. proj .. "/b.ml | edit " .. proj .. "/c.ml")
  vim.cmd("buffer " .. vim.fn.bufnr(proj .. "/b.ml"))
  local before = require("tabs").index(api.nvim_get_current_buf())
  press(super "w", 300)
  press(super "S-t", 400)
  local after = require("tabs").index(api.nvim_get_current_buf())
  expect(name_of(api.nvim_get_current_win()) == "b.ml", "reopened " .. name_of(api.nvim_get_current_win()))
  expect(after == before, ("back at %s, was %s"):format(tostring(after), tostring(before)))
end)

-- fe-nvim jumps from a review diff with `tcd DIR | edit +N FILE` (2026-11-21).
-- Inside tmux the second file brings the bar in, a row shorter for every
-- pane; with 'splitkeep' "topline" the cursor at the 'scrolloff' edge was
-- pushed up (N 47 -> 46, N 196 -> 191). This Neovim fakes Neovide, so the
-- tmux bar is switched on here.
check("Tab bar: appearing for a second file keeps `tcd DIR | edit +N` on line N, tree open", function()
  local util, tabs = require "util", require "tabs"
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local file, lines = dir .. "/long.txt", {}
  for i = 1, 200 do
    lines[i] = "line " .. i
  end
  vim.fn.writefile(lines, file)
  local in_mux = util.in_mux
  util.in_mux = true
  tabs.setup()
  local ok, err = pcall(function()
    require("explorer").show()
    wait_until(function()
      return tree_win() ~= nil
    end)
    expect(tree_win(), "the tree did not open")
    expect(vim.bo.filetype ~= "NvimTree", "focus went to the tree")
    -- The screen's last line the cursor may sit on, and a line near the end.
    for _, n in ipairs { vim.fn.winheight(0) - 1, 196 } do
      wait_until(function()
        return vim.o.showtabline == 0
      end)
      expect(vim.o.showtabline == 0, "the bar shows with one file")
      press((":tcd %s | edit +%d %s<CR>"):format(dir, n, file), 400)
      wait_until(function()
        return vim.o.showtabline == 2
      end)
      wait(200)
      expect(vim.o.showtabline == 2, "the bar did not come in for a second file")
      local at, top, bot = vim.fn.line ".", vim.fn.line "w0", vim.fn.line "w$"
      expect(at == n, ("edit +%d left the cursor on line %d (lines %d-%d on screen)"):format(n, at, top, bot))
      expect(top <= n and n <= bot, ("line %d is off screen (%d-%d)"):format(n, top, bot))
      vim.cmd("tcd " .. proj .. " | edit " .. proj .. "/a.ml | bwipeout! " .. vim.fn.bufnr(file))
    end
  end)
  util.in_mux = in_mux
  tabs.setup()
  vim.cmd("tcd " .. proj)
  vim.fn.delete(dir, "rf")
  expect(ok, err)
end)

-- ── Friction notes, 2026-10-25 ───────────────────────────────────────────

check("A window resize scales every pane; the terminal is never squeezed to a strip", function()
  expect(vim.env.TMUX, "SKIP not inside tmux")
  local editor = api.nvim_get_current_win()
  -- A bare shell: this check is about the pane, and a zsh that loads nvm takes
  -- a second, or 20 and more on a busy machine (tests run at nice 19).
  local shell = vim.o.shell
  vim.o.shell = "sh"
  local made, term = pcall(editor_and_terminal)
  vim.o.shell = shell
  expect(made, term)
  api.nvim_win_set_width(term, 60)
  local buf = api.nvim_win_get_buf(term)
  vim.fn.chansend(
    vim.b[buf].terminal_job_id,
    "clear; printf 'line %s: the quick brown fox jumps over the lazy dog and keeps running\\n' 1 2 3 4 5 6\n"
  )
  -- Only text already there can rewrap.
  local function shell_text()
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  end
  for _ = 1, 300 do
    if shell_text():find "line 6: the quick brown fox" then
      break
    end
    wait(100)
  end
  expect(shell_text():find "line 6: the quick brown fox", "the shell printed nothing:\n" .. shell_text())
  local ok, err = pcall(function()
    screen(100)
    expect(vim.o.columns == 100, "the screen did not shrink: " .. vim.o.columns)
    local w = api.nvim_win_get_width(term)
    expect(math.abs(w - 30) <= 2, "after shrinking to 100 columns the terminal is " .. w .. " wide, not about 30")
    screen(200)
    w = api.nvim_win_get_width(term)
    expect(math.abs(w - 60) <= 1, "back at 200 columns the terminal is " .. w .. " wide, not 60")
    expect(math.abs(api.nvim_win_get_width(editor) - 139) <= 1, "editor " .. api.nvim_win_get_width(editor))
    -- The shell's text rewrapped with the pane, never one letter per line.
    local text = shell_text()
    expect(text:find "line 6: the quick brown fox", "the terminal text is mangled:\n" .. text)
  end)
  screen(200)
  expect(ok, err)
end)

check("A resize and back keeps each pane's view (zoom, herdr split; 2026-11-08)", function()
  expect(vim.env.TMUX, "SKIP not inside tmux")
  vim.cmd "only | enew"
  local buf = api.nvim_get_current_buf()
  local lines = {}
  for i = 1, 300 do
    lines[i] = ("let long_name_%d = %q"):format(
      i,
      i .. " the quick brown fox jumps over the lazy dog and keeps running far"
    )
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.wo.wrap = true
  vim.fn.winrestview { topline = 139, lnum = 150 }
  wait(500)
  local top = vim.fn.line "w0"
  local ok, err = pcall(function()
    -- 30 columns wrap each line four times: Neovim scrolls the pane (139 ->
    -- 144) and, without the fix, back at 200 stops short (142).
    screen(30)
    screen(200)
    expect(vim.fn.line "w0" == top, ("back at 200 columns the first line is %d, was %d"):format(vim.fn.line "w0", top))
    expect(vim.fn.line "." == 150, "the cursor moved to " .. vim.fn.line ".")
  end)
  screen(200)
  vim.cmd("bwipe! " .. buf)
  expect(ok, err)
end)

check("Neovide started in a tmux or herdr shell never hands pane keys to it", function()
  -- This Neovim is that case: g:neovide is set and $TMUX is the test's tmux.
  expect(vim.env.TMUX, "SKIP not inside tmux")
  vim.cmd "only | enew"
  local real, sent = vim.system, {}
  vim.system = function(argv, ...)
    local cmd = type(argv) == "table" and vim.fs.basename(argv[1]) or ""
    if cmd == "tmux" or cmd == "herdr" or cmd == "herdr-keys" then
      sent[#sent + 1] = table.concat(argv, " ")
      return {
        wait = function()
          return { code = 0, stdout = "", stderr = "" }
        end,
      }
    end
    return real(argv, ...)
  end
  -- One pane: each key is at Neovim's edge (focus, swap, resize) or has
  -- nothing to zoom, so a multiplexer Neovim runs in would get it.
  local ok, err = pcall(function()
    press(super "Right")
    press(super "S-Right")
    press(super "=")
    press(super "f")
  end)
  vim.system = real
  expect(ok, err)
  expect(#sent == 0, "sent to the multiplexer: " .. table.concat(sent, "; "))
end)

check("Every Space key in the key hints has a name (OCaml, Python, Markdown, Org files too)", function()
  local missing = {}
  for _, file in ipairs { "a.ml", "a.mli", "hello.py", "README.md", "README.org" } do
    vim.cmd("edit " .. proj .. "/" .. file)
    wait(150)
    for _, mode in ipairs { "n", "x" } do
      local maps = vim.list_extend(api.nvim_get_keymap(mode), api.nvim_buf_get_keymap(0, mode))
      for _, m in ipairs(maps) do
        if m.lhs:sub(1, 1) == " " and #m.lhs > 1 and (m.desc or "") == "" then
          missing[#missing + 1] = file .. " " .. mode .. " <Space>" .. m.lhs:sub(2) .. " = " .. tostring(m.rhs)
        end
      end
    end
  end
  expect(#missing == 0, "no name: " .. table.concat(missing, ", "))
end)

check("A folder opened at start shows the tree at its full width, not a one-cell strip", function()
  vim.fn.mkdir(proj .. "/sub-start", "p")
  local editor = api.nvim_get_current_win()
  require("projects").open_folder(proj .. "/sub-start", { startup = true })
  wait(600)
  local tree = tree_win()
  expect(tree, "no tree")
  expect(api.nvim_win_get_width(tree) >= 25, "the tree is " .. api.nvim_win_get_width(tree) .. " cells wide")
  expect(api.nvim_get_current_win() == editor, "focus moved to the tree")
  vim.cmd("cd " .. proj)
end)

check("Alt/Cmd+O lists recent projects first, newest first, with their age; typing keeps them on top", function()
  local real = function(path)
    return vim.uv.fs_realpath(vim.fn.expand(path))
  end
  local sessions = vim.fn.stdpath "state" .. "/sessions"
  vim.fn.mkdir(sessions, "p")
  local function session(dir, age)
    local file = session_file(real(dir))
    vim.fn.writefile({ "" }, file)
    vim.uv.fs_utime(file, os.time() - age, os.time() - age)
  end
  for _, d in ipairs { "alphabet", "zeta-recent", "alpbet" } do
    vim.fn.mkdir(proj .. "/" .. d, "p")
  end
  session(proj .. "/alphabet", -60)
  session(proj .. "/zeta-recent", 7200)
  -- Never a project: home, and agents' scratch folders under ~/.cache.
  session("~", -120)
  local cache = vim.fn.glob("~/.cache/*/", false, true)[1]
  if cache then
    session(cache, -120)
  end
  press(super "o", 1500)
  expect(picker_active(), "no folder picker")
  local items = MiniPick.get_picker_items()
  local function path(item)
    return type(item) == "table" and item.path or tostring(item)
  end
  expect(path(items[1]) == real(proj .. "/alphabet"), "first row is " .. path(items[1]))
  local zeta
  for _, item in ipairs(items) do
    expect(path(item) ~= real "~", "home is listed")
    expect(not cache or path(item) ~= real(cache), "a ~/.cache folder is listed")
    if path(item) == real(proj .. "/zeta-recent") then
      zeta = item
    end
  end
  expect(type(zeta) == "table" and zeta.recent == "2h ago", "zeta-recent shows " .. vim.inspect(zeta))
  -- "alpbet" matches the plain folder alpbet better, but the recent
  -- alphabet stays on top.
  press("alpbet", 400)
  local first = MiniPick.get_picker_matches().all[1]
  expect(path(first) == real(proj .. "/alphabet"), "typing put " .. path(first) .. " on top")
  press("<Esc>", 200)
end)

-- ── Space key names, change keys, symbols, OCaml gt ──────────────────────

-- What mini.clue would show after Space, in this buffer and mode: keys with
-- no name, and groups (a prefix of 2+ keys) with no name.
local function unnamed_space_keys(mode)
  local missing, keys, groups = {}, {}, {}
  for _, src in ipairs { api.nvim_get_keymap(mode), api.nvim_buf_get_keymap(0, mode) } do
    for _, m in ipairs(src) do
      local k = vim.keycode(m.lhs)
      if k:sub(1, 1) == " " and #k > 1 then
        keys[k] = keys[k] or (m.desc or "")
      end
    end
  end
  local cfg = vim.list_extend(vim.deepcopy(MiniClue.config.clues), (vim.b.miniclue_config or {}).clues or {})
  for _, c in ipairs(cfg) do
    local modes = type(c.mode) == "table" and c.mode or { c.mode }
    if c.keys and vim.tbl_contains(modes, mode) then
      local d = type(c.desc) == "function" and c.desc() or c.desc
      groups[vim.keycode(c.keys)] = d
    end
  end
  for k, d in pairs(keys) do
    if d == "" then
      missing[#missing + 1] = mode .. " key" .. k:gsub(" ", "SPC ")
    end
    for i = 2, #k - 1 do
      if not keys[k:sub(1, i)] and not groups[k:sub(1, i)] then
        missing[#missing + 1] = mode .. " group" .. k:sub(1, i):gsub(" ", "SPC ")
      end
    end
  end
  return missing, groups
end

check("Every Space key and Space group has a name (OCaml, org, Python; normal and selection)", function()
  local missing = {}
  for _, f in ipairs { "a.ml", "a.mli", "README.org", "hello.py", "a.ml" } do
    vim.cmd("edit! " .. f)
    wait(f == "README.org" and 600 or 150)
    for _, mode in ipairs { "n", "x" } do
      for _, m in ipairs((unnamed_space_keys(mode))) do
        missing[#missing + 1] = f .. " " .. m
      end
    end
  end
  table.sort(missing)
  expect(#missing == 0, "unnamed: " .. table.concat(vim.fn.uniq(missing), ", "))
  vim.cmd "edit! a.ml"
  local _, groups = unnamed_space_keys "n"
  expect(groups[" o"] == "+OCaml", "Space o in OCaml is " .. tostring(groups[" o"]))
  vim.cmd "edit! README.org"
  _, groups = unnamed_space_keys "n"
  expect(groups[" o"] == "+Org", "Space o in org is " .. tostring(groups[" o"]))
  expect(groups[" g"] == "+Git changes", "no +Git changes group")
end)

check("Change keys: Alt+F5 jumps to the next change, Space g s stages it, Space g r undoes one", function()
  local f = proj .. "/hunk.ml"
  vim.fn.writefile({ "let a = 1", "let b = 2", "let c = 3", "let d = 4", "let e = 5", "let f = 6" }, f)
  git(proj, "add", "hunk.ml")
  git(proj, "commit", "-qm", "hunk base")
  vim.cmd("edit! " .. f)
  api.nvim_buf_set_lines(0, 1, 2, false, { "let b = 20" })
  api.nvim_buf_set_lines(0, 4, 5, false, { "let e = 50" })
  vim.cmd "silent write"
  for _ = 1, 20 do
    wait(150)
    local d = MiniDiff.get_buf_data(0)
    if d and #d.hunks == 2 then
      break
    end
  end
  vim.fn.cursor(1, 1)
  press("<M-F5>", 200)
  expect(vim.fn.line "." == 2, "Alt+F5 went to line " .. vim.fn.line ".")
  -- Each jump says which change it is and what it did, in the bottom line.
  local said = table.concat(api.nvim_buf_get_lines(require("vim._core.ui2").bufs.cmd, 0, -1, false), " ")
  expect(said:find "Change 1 of 2: 1 line changed", "the bottom line said '" .. said .. "'")
  press("i", 50)
  press("<M-F5>", 200)
  expect(vim.fn.line "." == 5, "Alt+F5 from Insert went to line " .. vim.fn.line ".")
  press("<Esc>", 50)
  press("<M-S-F5>", 200)
  expect(vim.fn.line "." == 2, "Alt+Shift+F5 went to line " .. vim.fn.line ".")
  press(" gs", 400)
  local staged = git(proj, "diff", "--cached", "--", "hunk.ml").stdout or ""
  expect(staged:find "let b = 20" and not staged:find "let e = 50", "staged: " .. staged)
  vim.fn.cursor(5, 1)
  press(" gr", 300)
  expect(vim.fn.getline(5) == "let e = 5", "Space g r left line 5 as " .. vim.fn.getline(5))
  press(" gp", 200)
  expect(MiniDiff.get_buf_data(0).overlay == true, "Space g p showed no old lines")
  press(" gp", 200)
  vim.cmd "silent! write"
  git(proj, "reset", "-q")
  vim.cmd "bwipeout!"
  vim.fn.delete(f)
end)

check("Change keys (Mercurial): gutter hunks, Alt+F5 jump, Space g p overlay, Space g r undo, commit clears", function()
  if vim.fn.executable "hg" == 0 then
    error("SKIP: hg not on PATH", 0)
  end
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function hg(...)
    return vim.system({ "hg", ... }, { cwd = dir, text = true }):wait(10000)
  end
  local f = dir .. "/hunk.ml"
  vim.fn.writefile({ "let a = 1", "let b = 2", "let c = 3", "let d = 4", "let e = 5" }, f)
  hg("init")
  hg("add", "hunk.ml")
  hg("commit", "-u", "test <t@t>", "-m", "base")
  local ok, err = pcall(function()
    vim.cmd("edit! " .. f)
    api.nvim_buf_set_lines(0, 1, 2, false, { "let b = 20" })
    api.nvim_buf_set_lines(0, 4, 5, false, { "let e = 50" })
    vim.cmd "silent write"
    wait_until(function()
      local d = MiniDiff.get_buf_data(0)
      return d and d.summary.source_name == "hg" and #d.hunks == 2
    end, 4000)
    local d = MiniDiff.get_buf_data(0)
    expect(d and d.summary.source_name == "hg" and #d.hunks == 2, "hg hunks: " .. vim.inspect(d and d.summary))
    vim.fn.cursor(1, 1)
    press("<M-F5>", 200)
    expect(vim.fn.line "." == 2, "Alt+F5 went to line " .. vim.fn.line ".")
    local said = table.concat(api.nvim_buf_get_lines(require("vim._core.ui2").bufs.cmd, 0, -1, false), " ")
    expect(said:find "Change 1 of 2: 1 line changed" and not said:find "s stage", "bottom line said '" .. said .. "'")
    press(" gp", 200)
    expect(MiniDiff.get_buf_data(0).overlay == true, "Space g p showed no old lines")
    press(" gp", 200)
    vim.fn.cursor(5, 1)
    press(" gr", 300)
    expect(vim.fn.getline(5) == "let e = 5", "Space g r left line 5 as " .. vim.fn.getline(5))
    vim.cmd "silent write"
    -- Committing updates .hg/dirstate and clears the remaining gutter hunk.
    hg("commit", "-u", "test <t@t>", "-m", "change b")
    wait_until(function()
      local cur = MiniDiff.get_buf_data(0)
      return cur and #cur.hunks == 0
    end, 4000)
    expect(#MiniDiff.get_buf_data(0).hunks == 0, "commit did not clear hg hunks")
  end)
  vim.cmd "silent! bwipeout!"
  vim.fn.delete(dir, "rf")
  if not ok then
    error(err, 0)
  end
end)

check("Space f s lists the project's symbols from ocamllsp", function()
  vim.system({ "dune", "build", "@check" }, { cwd = proj }):wait(60000)
  vim.cmd "edit! b.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  wait(800)
  vim.cmd "edit! a.ml"
  wait(300)
  press(" fs", 300)
  local items = {}
  for _ = 1, 30 do
    wait(200)
    items = picker_active() and MiniPick.get_picker_items() or {}
    if #items > 0 then
      break
    end
  end
  local text = table.concat(
    vim.tbl_map(function(i)
      return type(i) == "table" and (i.text or "") or tostring(i)
    end, items),
    "\n"
  )
  press("<Esc>", 200)
  expect(text:find "helper" and text:find "greeting", "symbols listed: " .. text:sub(1, 200))
end)

-- The label flash shows on a match, read from its extmarks.
local function flash_labels(buf)
  local labels = {}
  for _, ns in pairs(api.nvim_get_namespaces()) do
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      for _, chunk in ipairs(m[4].virt_text or {}) do
        if chunk[2] == "FlashLabel" then
          labels[#labels + 1] = { row = m[2], col = m[3], label = chunk[1] }
        end
      end
    end
  end
  return labels
end

check("s jumps with flash: letters, then a label; also after an operator and in OCaml; f and / stay stock", function()
  vim.cmd "edit! c.ml"
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "let alpha = 1", "let beta = 2", "let zeta = alpha + beta" })
  vim.fn.cursor(1, 1)
  for _, m in ipairs { "n", "x", "o" } do
    local s = vim.fn.maparg("s", m, false, true)
    expect(s.desc and s.desc:find("flash", 1, true), "s in mode " .. m .. ": " .. vim.inspect(s.desc))
  end
  press("s", 150)
  press("ze", 300)
  local labels = flash_labels(buf)
  expect(#labels == 1 and labels[1].row == 2, "labels: " .. vim.inspect(labels))
  press(labels[1].label, 200)
  local at = api.nvim_win_get_cursor(0)
  expect(at[1] == 3 and at[2] == 4, "s ze <label> left the cursor at " .. vim.inspect(at))
  -- After an operator: gU s <letters> <label> uppercases through the
  -- match's first letter, as gUf does (ds, cs and ys are vim-surround's).
  vim.fn.cursor(3, 1)
  press("gUs", 150)
  press("+ ", 300)
  labels = flash_labels(buf)
  press(labels[1] and labels[1].label or "<Esc>", 200)
  local upper = api.nvim_buf_get_lines(buf, 2, 3, false)[1]
  expect(upper == "LET ZETA = ALPHA + beta", "gUs: " .. upper)
  vim.cmd "silent! undo 0"
  vim.cmd "edit! c.ml"
  expect(vim.fn.maparg("f", "n") == "" and vim.fn.maparg("/", "n") == "", "f or / is mapped")
  expect(require("flash.config").modes.search.enabled == false, "flash takes over / search")
  -- The label is the one filled cell: readable, and matches carry no fill.
  local label = api.nvim_get_hl(0, { name = "FlashLabel", link = false })
  local r = label.fg and label.bg and contrast(label.fg, label.bg) or 0
  expect(r >= 4.5, ("FlashLabel contrast %.2f"):format(r))
  expect(not api.nvim_get_hl(0, { name = "FlashMatch", link = false }).bg, "FlashMatch paints a background")
end)

check("vim-surround: ys, cs, ds, visual S, and . repeats ys; each key has a name; the cursor stays in the text", function()
  vim.cmd "edit! c.ml"
  local buf = api.nvim_get_current_buf()
  local function line()
    return api.nvim_buf_get_lines(buf, 0, 1, false)[1]
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, { "start other", "wrap me" })
  vim.fn.cursor(1, 1)
  press("ysiw)", 300)
  local added = line()
  vim.fn.cursor(1, 9)
  press(".", 300)
  local repeated = line()
  -- While cs, ds or S wait for the bracket the cursor stays in the text: the
  -- plugin's own `:<C-U>call` keys put it on the command line, a hidden grid
  -- with 'cmdheight' 0, which Neovide drew in the top-left cell.
  local cmdlines = {}
  local counter = api.nvim_create_autocmd("CmdlineEnter", {
    callback = function()
      cmdlines[#cmdlines + 1] = vim.fn.getline(1)
    end,
  })
  vim.fn.cursor(1, 2)
  press("cs)]", 300)
  local changed = line()
  press("ds]", 300)
  local deleted = line()
  press("ysiw(", 300)
  local spaced = line()
  vim.fn.cursor(2, 1)
  press("viwS\"", 300)
  local wrapped = api.nvim_buf_get_lines(buf, 1, 2, false)[1]
  -- v$ takes in the line break: S) still closes on the same line, not at
  -- the start of the next. V + S) keeps the pair on lines of their own.
  local pipe = { "  |> List.filter ~f:keep", "  |> List.sort" }
  api.nvim_buf_set_lines(buf, 0, -1, false, pipe)
  vim.fn.cursor(1, 6)
  press("v$S)", 300)
  local to_eol = api.nvim_buf_get_lines(buf, 0, -1, false)
  api.nvim_buf_set_lines(buf, 0, -1, false, pipe)
  vim.fn.cursor(1, 6)
  press("VS)", 300)
  local block = #api.nvim_buf_get_lines(buf, 0, -1, false)
  api.nvim_del_autocmd(counter)
  vim.cmd "silent! undo 0"
  vim.cmd "edit! c.ml"
  expect(added == "(start) other", "ysiw): " .. added)
  expect(repeated == "(start) (other)", ". after ysiw): " .. repeated)
  expect(changed == "[start] (other)", "cs)]: " .. changed)
  expect(deleted == "start (other)", "ds]: " .. deleted)
  expect(spaced == "( start ) (other)", "ysiw( (an opening bracket adds spaces): " .. spaced)
  expect(wrapped == '"wrap" me', 'viwS": ' .. wrapped)
  local want = { "  |> (List.filter ~f:keep)", "  |> List.sort" }
  expect(vim.deep_equal(to_eol, want), "v$S): " .. table.concat(to_eol, " / "))
  expect(block == 4, "VS) no longer puts the pair on lines of their own")
  expect(#cmdlines == 0, "cs, ds or S opened the command line, at: " .. table.concat(cmdlines, "; "))
  for _, k in ipairs { { "n", "ds" }, { "n", "cs" }, { "n", "ys" }, { "n", "yss" }, { "x", "S" } } do
    local m = vim.fn.maparg(k[2], k[1], false, true)
    expect(m.desc and m.desc:find("^Surround"), k[1] .. " " .. k[2] .. " desc: " .. vim.inspect(m.desc))
  end
  expect(vim.fn.maparg("S", "n", false, true).desc == "Change, keep the clipboard", "normal S changed")
end)

check("vim-surround's <Plug> keys say what they do (tools/lookup check)", function()
  -- plugins.lua remaps these five; lookup.py check counts a desc that is
  -- empty or only the keys it runs ("<Cmd>call ...") as none.
  local plugs = { { "n", "Dsurround" }, { "n", "Csurround" }, { "n", "CSurround" } }
  vim.list_extend(plugs, { { "x", "VSurround" }, { "x", "VgSurround" } })
  for _, k in ipairs(plugs) do
    local m = vim.fn.maparg("<Plug>" .. k[2], k[1], false, true)
    local named = m.desc and m.desc ~= "" and not m.desc:find "^<"
    expect(named, k[1] .. " <Plug>" .. k[2] .. " desc: " .. vim.inspect(m.desc))
  end
end)

check("OCaml gt wraps a motion, a selection or a line in (fun () -> ...)", function()
  vim.cmd "edit! c.ml"
  api.nvim_buf_set_lines(0, 0, -1, false, { "let x = foo bar", "  let y = é 1", "let z = 3" })
  vim.fn.cursor(1, 9)
  press("gt$", 150)
  expect(vim.fn.getline(1) == "let x = (fun () -> foo bar)", "gt$ made: " .. vim.fn.getline(1))
  vim.fn.cursor(2, 11)
  press("vgt", 150)
  expect(vim.fn.getline(2) == "  let y = (fun () -> é) 1", "v gt made: " .. vim.fn.getline(2))
  vim.fn.cursor(3, 1)
  press("gtt", 150)
  expect(vim.fn.getline(3) == "(fun () -> let z = 3)", "gtt made: " .. vim.fn.getline(3))
  vim.cmd "edit! hello.py"
  expect(vim.fn.maparg("gt", "n", false, true).buffer ~= 1, "gt is mapped outside OCaml")
  vim.cmd "edit! c.ml"
  vim.cmd "silent! undo 0"
  vim.cmd "edit! c.ml"
end)

check("A failing expect test from dune -w is an error at its [%expect] with only the changed lines; ]d shows them", function()
  vim.cmd "edit! b.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local client = vim.lsp.get_clients({ bufnr = buf, name = "ocamllsp" })[1]
  expect(client, "ocamllsp not attached")
  -- ocamllsp's own first report for b.ml would replace the fake one below.
  wait(1500)
  -- The shape ocamllsp 1.17 passes on from Dune RPC: line 1, patdiff's
  -- header, then its hunks with the whole file around them. With CI set,
  -- dune's diff command comes first (checked below with expect_diffs).
  local message = table.concat({
    "------ b.ml",
    "++++++ b.ml.corrected",
    'File "b.ml", line 3, characters 0-1:',
    " |let helper x = x + 1",
    "-|    old",
    "+|    new",
    'File "b.ml", line 5, characters 2-4:',
    " |type point",
    "-|    5:00 /km",
    "+|    5:00 /mi",
  }, "\n")
  local zero = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }
  vim.lsp.handlers["textDocument/publishDiagnostics"](nil, {
    uri = vim.uri_from_bufnr(buf),
    diagnostics = {
      { range = zero, severity = 1, source = "dune", message = message },
      { range = zero, severity = 1, source = "ocamllsp", message = "(cd x) is left alone" },
    },
  }, { client_id = client.id, method = "textDocument/publishDiagnostics" })
  local ds = vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR })
  table.sort(ds, function(a, b)
    return a.lnum < b.lnum
  end)
  local got = vim.tbl_map(function(d)
    return ("%d:%d-%d %s"):format(d.lnum, d.col, d.end_col, d.message)
  end, ds)
  local head = require("lsp").expect_diffs({ { range = zero, source = "dune", message = message } })[1].message
  expect(head:match "^expect test output differs", "header: " .. head)
  local ci = "(cd _build/default && /x/patdiff -keep-whitespace -location-style omake b.ml b.ml.corrected)\n"
  local with_cmd = require("lsp").expect_diffs({ { range = zero, source = "dune", message = ci .. message } })
  expect(#with_cmd == 2 and with_cmd[1].message == head, "with dune's command first: " .. vim.inspect(with_cmd))
  expect(#ds == 3, "diagnostics: " .. vim.inspect(got))
  expect(got[1] == "0:0-0 (cd x) is left alone", "other diagnostic changed: " .. tostring(got[1]))
  expect(got[2] and got[2]:find("^2:0%-1 expect test.-\n%-|    old\n%+|    new$"), "first hunk: " .. tostring(got[2]))
  expect(got[3] and got[3]:find("^4:2%-4 expect test.-\n%-|    5:00 /km\n%+|    5:00 /mi$"), "second hunk: " .. tostring(got[3]))
  vim.fn.cursor(2, 1)
  press("]d", 400)
  local text = ""
  for _, w in ipairs(api.nvim_list_wins()) do
    local fb = api.nvim_win_get_buf(w)
    if api.nvim_win_get_config(w).relative ~= "" and not vim.tbl_contains({ "msg", "cmd" }, vim.bo[fb].filetype) then
      text = text .. table.concat(api.nvim_buf_get_lines(fb, 0, -1, false), "\n")
    end
  end
  expect(vim.fn.line "." == 3 and text:find("+|    new", 1, true), "]d to line " .. vim.fn.line "." .. ", float: " .. text)
  close_floats()
  vim.diagnostic.reset(nil, buf)
end)

check("A failing expect test from a colour terminal's dune -w shows what the test printed", function()
  -- Captured from ocamllsp 2026-11-17 (dune 3.23, `dune test -w` in a colour
  -- terminal, so patdiff ran without -ascii): a one-line change comes as a
  -- single `!|` line, old and new words run together, told apart only by
  -- colour. Context lines trimmed.
  local message = table.concat({
    "(cd _build/default && /x/patdiff -keep-whitespace -location-style omake units/t.ml units/t.ml.corrected)",
    "------ units/t.ml",
    "++++++ units/t.ml.corrected",
    'File "units/t.ml", line 3, characters 0-1:',
    " |  [%expect",
    " |    {|",
    "!|    (proj/readme.md proj/src/main.ml)",
    " |    (big.iso)",
    " |    |}]",
  }, "\n")
  local zero = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }
  local d = { range = zero, source = "dune", message = message }
  -- Dune 3.23 keeps the .corrected as _build/.promotion-staging/<file>.
  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/_build/default/units", "p")
  vim.fn.mkdir(root .. "/_build/.promotion-staging/units", "p")
  local before = { "  [%expect", "    {|", "    (proj/readme.md proj/src/main.ml)", "    (big.iso)", "    |}]" }
  local after = vim.deepcopy(before)
  after[3] = "    (readme.md main.ml)"
  vim.fn.writefile(before, root .. "/_build/default/units/t.ml")
  vim.fn.writefile(after, root .. "/_build/.promotion-staging/units/t.ml")
  local got = require("lsp").expect_diffs({ d }, root)
  local shown = got[1] and got[1].message or ""
  expect(
    #got == 1
      and got[1].range.start.line == 2
      and shown:find("\n%-|    %(proj/readme.md proj/src/main.ml%)\n%+|    %(readme.md main.ml%)$"),
    "from the build files: " .. vim.inspect(got)
  )
  -- Without the files, the message's own `!|` line shows, with a note.
  local text = require("lsp").expect_diffs({ d })[1].message
  expect(text:find("\n!|    (proj/readme.md proj/src/main.ml)\n(!| is", 1, true), "from the message: " .. text)
  -- A hunk with no changed line found shows its lines, not the header alone.
  local bare = message:gsub("!|", " |")
  text = require("lsp").expect_diffs({ { range = zero, source = "dune", message = bare } })[1].message
  expect(text:find(" |    (big.iso)", 1, true), "no changed line: " .. text)
  vim.fn.delete(root, "rf")
end)

check("OCaml errors fixed and saved leave the buffer: a server not attached to it adds none", function()
  -- 2026-11-22: a second ocamllsp, rooted above the project, heard the
  -- project's dune -w too and put its own errors on the file; they stayed
  -- after the fix.
  local dir = proj .. "/stale"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "(library (name stale))" }, dir .. "/dune")
  vim.fn.writefile({ 'let n : int = "not an int"' }, dir .. "/stale.ml")
  -- Built once first, so the first-build restart (lsp.lua) stays out of it.
  vim.system({ "dune", "build", "@stale/check" }, { cwd = proj }):wait(60000)
  vim.cmd("edit! " .. dir .. "/stale.ml")
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local own = vim.lsp.get_clients({ bufnr = buf, name = "ocamllsp" })[1]
  local other = vim.lsp.start(
    { name = "ocamllsp", cmd = { "ocamllsp" }, root_dir = vim.fs.dirname(proj) },
    { attach = false }
  )
  local dune = vim.system({ "dune", "build", "-w", "@stale/check" }, { cwd = proj })
  local function errors(client_id)
    local ns = vim.lsp.diagnostic.get_namespace(client_id)
    return vim.diagnostic.get(buf, { namespace = ns, severity = vim.diagnostic.severity.ERROR })
  end
  local ok, err = pcall(function()
    expect(own and other and own.id ~= other, "two servers: " .. vim.inspect { own and own.id, other })
    wait_until(function()
      return vim.iter(errors(own.id)):any(function(d)
        return d.source == "dune"
      end)
    end, 30000)
    expect(#errors(own.id) > 0, "no error from the build")
    wait(4000) -- the other server hears the same build
    expect(#errors(other) == 0, "errors from the server not attached: " .. vim.inspect(errors(other)))
    api.nvim_buf_set_lines(buf, 0, -1, false, { "let n : int = 1" })
    vim.cmd "write"
    wait_until(function()
      return #vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR }) == 0
    end, 30000)
    local left = vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR })
    expect(#left == 0, "errors left after the fix: " .. vim.inspect(left))
  end)
  dune:kill(15)
  dune:wait(5000)
  if other then
    vim.lsp.get_client_by_id(other):stop(true)
  end
  vim.cmd("bwipeout! " .. buf)
  vim.fn.delete(dir, "rf")
  expect(ok, err)
end)

check("OCaml shows each top-level let's type above it (ocamllsp code lens)", function()
  vim.cmd "edit! b.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local titles = {}
  for _ = 1, 40 do
    titles = vim.tbl_map(function(l)
      return l.lens.command and l.lens.command.title or ""
    end, vim.lsp.codelens.get { bufnr = buf })
    if #titles > 0 then
      break
    end
    wait(250)
  end
  expect(vim.tbl_contains(titles, "int -> int"), "lenses: " .. vim.inspect(titles))
end)

check("A code lens whose let now ends past the file's end draws no error after a reload", function()
  -- The lens arrives while the file is hidden, then the file is rewritten
  -- shorter on disk and reloaded: the stale lens (rows 3-5) sat on row 3 of
  -- a 3-line file, and every redraw raised "Decoration provider "win"
  -- (ns=nvim.lsp.codelens): ... Index out of bounds".
  local file = proj .. "/lens_reload.ml"
  vim.fn.writefile({ "open! Core", "", "let f x =", "  x", "  + 1000000", ";;" }, file)
  vim.cmd "edit! lens_reload.ml"
  local lb = api.nvim_get_current_buf()
  vim.cmd "edit! b.ml"
  for _ = 1, 40 do
    if #vim.lsp.codelens.get { bufnr = lb } > 0 then
      break
    end
    wait(250)
  end
  expect(#vim.lsp.codelens.get { bufnr = lb } > 0, "no lens for lens_reload.ml")
  vim.fn.writefile({ "open! Core", "", "let f x = x" }, file)
  vim.cmd "messages clear"
  vim.cmd "checktime"
  vim.cmd("buffer " .. lb)
  vim.cmd "redraw"
  wait(300)
  local messages = vim.fn.execute "messages"
  -- The new text's lens still comes: one, on `let f x = x`.
  local lens = {}
  for _ = 1, 20 do
    lens = vim.tbl_map(function(l)
      return l.lens.range["end"].line
    end, vim.lsp.codelens.get { bufnr = lb })
    if vim.deep_equal(lens, { 2 }) then
      break
    end
    wait(250)
  end
  api.nvim_buf_delete(lb, { force = true })
  vim.fn.delete(file)
  expect(not messages:find("Decoration provider", 1, true), "messages: " .. messages)
  expect(vim.deep_equal(lens, { 2 }), "lens rows after the reload: " .. vim.inspect(lens))
end)

check("A code lens running past the file's end (server out of step) is skipped, not an error per redraw", function()
  -- 2026-11-13: after binary text was pasted and undone, ocamllsp's copy of
  -- a 17-line file kept 190 lines, and its lens for the current version ran
  -- to line 190: every redraw raised "Decoration provider "win" ...".
  local file = proj .. "/lens_desync.ml"
  vim.fn.writefile({ "let a = 1", "", "let b = 2" }, file)
  vim.cmd "edit! lens_desync.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local provider
  for _ = 1, 40 do
    provider = require("vim.lsp._capability").all.codelens.active[buf]
    if provider and provider.version then
      break
    end
    wait(250)
  end
  local client = vim.lsp.get_clients({ bufnr = buf, name = "ocamllsp" })[1]
  expect(provider and provider.version and client, "no code lens answer for lens_desync.ml")
  local function lens(first, last, col, title)
    return {
      range = { start = { line = first, character = 0 }, ["end"] = { line = last, character = col } },
      command = { title = title, command = "" },
    }
  end
  vim.cmd "messages clear"
  -- The server's answer for the current version: one sane lens, one past the end.
  provider:handler(nil, { lens(0, 0, 9, "sane lens"), lens(2, 190, 42, "s\137PNG") }, {
    client_id = client.id,
    method = "textDocument/codeLens",
    bufnr = buf,
    version = vim.lsp.util.buf_versions[buf],
  })
  provider.row_version = {}
  vim.cmd "redraw"
  wait(100)
  local messages = vim.fn.execute "messages"
  local ns = api.nvim_get_namespaces()["nvim.lsp.codelens:" .. client.id]
  local drawn = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    for _, chunk in ipairs(m[4].virt_lines and m[4].virt_lines[1] or {}) do
      if chunk[1]:find "%S" then
        drawn[#drawn + 1] = m[2] .. ":" .. chunk[1]
      end
    end
  end
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(file)
  expect(not messages:find("Decoration provider", 1, true), "messages: " .. messages)
  expect(vim.deep_equal(drawn, { "0:sane lens" }), "lenses drawn: " .. vim.inspect(drawn))
end)

check("A non-exhaustive match names Alt+. Destruct, which on a case's pattern adds only the missing cases", function()
  local file = proj .. "/partial.ml"
  vim.fn.writefile(
    { "type t =", "  | Apple", "  | Banana", "  | Cherry", "", "let f x =", "  match x with", "  | Apple -> 1", ";;" },
    file
  )
  vim.cmd "edit! partial.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local warn
  for _ = 1, 40 do
    for _, d in ipairs(vim.diagnostic.get(buf)) do
      warn = d.message:find("not exhaustive", 1, true) and d or warn
    end
    if warn then
      break
    end
    wait(250)
  end
  local client = vim.lsp.get_clients({ bufnr = buf, name = "ocamllsp" })[1]
  local params = {
    textDocument = { uri = vim.uri_from_bufnr(buf) },
    range = { start = { line = 7, character = 4 }, ["end"] = { line = 7, character = 4 } },
    context = { diagnostics = {} },
  }
  local answer = client and client:request_sync("textDocument/codeAction", params, 5000, buf)
  local destruct
  for _, a in ipairs(answer and answer.result or {}) do
    destruct = a.title == "Destruct" and a or destruct
  end
  local new = destruct and destruct.edit and vim.json.encode(destruct.edit) or ""
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(file)
  expect(warn, "no non-exhaustive warning")
  local first = warn.message:match "^[^\n]*"
  local hint = "Alt+. on a case's pattern (after a |): Destruct adds the missing cases"
  expect(first:find(hint, 1, true), "warning: " .. warn.message)
  expect(new:find("Banana | Cherry", 1, true) and not new:find("Apple", 1, true), "Destruct on | Apple: " .. new)
end)

check("A non-exhaustive match whose cases are all guarded says to drop the last when, not Destruct", function()
  local file = proj .. "/guarded.ml"
  vim.fn.writefile({ "let f n =", "  match n with", "  | n when n > 0 -> 1", "  | n when n <= 0 -> 2", ";;" }, file)
  vim.cmd "edit! guarded.ml"
  local buf = api.nvim_get_current_buf()
  wait_for_lsp(buf)
  local warn
  for _ = 1, 40 do
    for _, d in ipairs(vim.diagnostic.get(buf)) do
      warn = d.message:find("not exhaustive", 1, true) and d or warn
    end
    if warn then
      break
    end
    wait(250)
  end
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(file)
  expect(warn, "no non-exhaustive warning")
  local first = warn.message:match "^[^\n]*"
  local msg = vim.inspect(warn.message)
  expect(first:find("drop the `when` on the last case", 1, true), "warning: " .. msg)
  expect(not first:find("Destruct", 1, true), "warning: " .. msg)
end)

check("Saving a file whose folder was moved away shows E212 alone, no formatter stack trace", function()
  local dir = proj .. "/gone"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "let x = 1" }, dir .. "/x.ml")
  vim.cmd "edit! gone/x.ml"
  local buf = api.nvim_get_current_buf()
  vim.fn.delete(dir, "rf")
  api.nvim_buf_set_lines(buf, 1, 1, false, { "let y =  2" })
  local ok, err = pcall(vim.cmd.write)
  api.nvim_buf_delete(buf, { force = true })
  err = tostring(err)
  expect(not ok and err:find("E212", 1, true) and not err:find("BufWritePre", 1, true), "save error: " .. err)
end)

check("Alt+. away from a seconder fix opens the language server's code actions", function()
  vim.cmd "edit! b.ml"
  wait_for_lsp(api.nvim_get_current_buf())
  local real, called = vim.lsp.buf.code_action, false
  vim.lsp.buf.code_action = function()
    called = true
  end
  vim.fn.cursor(1, 5)
  press(super ".", 300)
  vim.lsp.buf.code_action = real
  expect(called, "Alt+. did not open code actions")
end)

check(
  "Alt+L box: the wheel scrolls at once while an answer streams, and the stream never pulls the view back",
  function()
    -- Terminal Neovim's smooth scroll (plugins.lua), which this Neovide-mode
    -- run otherwise skips: its glide dropped wheel steps and dragged the view
    -- back down to the newest line.
    local animate = require "mini.animate"
    animate.setup {
      scroll = { timing = animate.gen_timing.linear { duration = 120, unit = "total" } },
      cursor = { enable = false },
      resize = { enable = false },
      open = { enable = false },
      close = { enable = false },
    }
    local g = require "goose"
    local saved = { g.session_argv, g.prewarm, vim.env.GOOSE_STUB_DELAY }
    g.session_argv = { "python3", "-I", vim.fn.stdpath "config" .. "/tests/goose/stub-claude.py" }
    g.prewarm = false
    vim.env.GOOSE_STUB_DELAY = "0.01"
    vim.cmd "edit! a.ml"
    local src = api.nvim_get_current_buf()
    press(super "l", 300)
    press("LONG please<CR>", 1500)
    local c = require("goose_ask").chat(src)
    local win = c and c.win
    local function top()
      return vim.fn.getwininfo(win)[1].topline
    end
    local before, moved, final = 0, 0, 0
    if win then
      before = top()
      local pos = api.nvim_win_get_position(win)
      for _ = 1, 5 do
        api.nvim_input_mouse("wheel", "up", "", 0, pos[1] + 3, pos[2] + 10)
      end
      wait(500)
      moved = top()
      for _ = 1, 40 do
        if not c.busy then
          break
        end
        wait(250)
      end
      final = top()
      g.kill_session(c.buf)
    end
    vim.g.minianimate_disable = true -- off again for the checks after this one
    g.session_argv, g.prewarm, vim.env.GOOSE_STUB_DELAY = saved[1], saved[2], saved[3]
    expect(win, "Alt+L opened no box")
    expect(moved <= before - 15, ("5 wheel steps up moved the top line %d -> %d"):format(before, moved))
    expect(final == moved, ("the stream moved the view %d -> %d"):format(moved, final))
  end
)

-- ── Seconder (Space r) status, 2026-11-08 ────────────────────────────────
-- "if i space r to add seconder, but i do stuff with the cursor, the prompt
-- goes away ... if the code has no issues ... it doesnt change a thing and its
-- kinda weird". goose.ask is stubbed: the answer comes 1.5 s after Space r.

-- The text drawn on the screen row of the cursor's line.
local function cursor_row_text()
  vim.cmd "redraw"
  local row = vim.fn.screenpos(0, vim.fn.line ".", 1).row
  local cells = {}
  for col = 1, vim.o.columns do
    cells[#cells + 1] = vim.fn.screenstring(row, col)
  end
  return table.concat(cells)
end

local function with_review(answer, fn)
  local g, sec = require "goose", require "seconder"
  local saved = { g.ask, sec.result_ms }
  local file = proj .. "/review_me.ml"
  local lines = {}
  for i = 1, 120 do
    lines[i] = ("let x_%d = %d"):format(i, i)
  end
  vim.fn.writefile(lines, file)
  vim.cmd("edit! " .. file)
  local answered = false
  g.ask = function(_, _, cb)
    vim.defer_fn(function()
      answered = true
      cb(answer)
    end, 1500)
  end
  local ok, err = pcall(fn, function()
    for _ = 1, 40 do
      if answered then
        break
      end
      wait(100)
    end
    wait(150)
  end)
  g.ask, sec.result_ms = saved[1], saved[2]
  vim.cmd "stopinsert"
  vim.cmd "silent! edit! a.ml"
  vim.fn.delete(file)
  if not ok then
    error(err, 0)
  end
end

check("Space r: the reviewing note stays on the cursor's line while you move and type", function()
  with_review('{"verdict":"seconded","reason":"fine","add":[],"delete":[],"reopen":[]}', function(done)
    press(" r", 300)
    -- The note before this fix read "seconder reading…" on line 1.
    expect(cursor_row_text():find "seconder re", "no note after Space r: " .. cursor_row_text())
    press("80G", 200)
    expect(cursor_row_text():find "seconder re", "note gone after 80G: " .. cursor_row_text())
    press("otyped while reviewing", 200)
    local typed = vim.fn.getline "."
    expect(cursor_row_text():find "seconder reviewing", "note gone while typing: " .. cursor_row_text())
    expect(typed == "typed while reviewing", "typing was blocked: " .. typed)
    expect(floats() == 0, floats() .. " popups opened")
    press("<Esc>", 100)
    done()
  end)
end)

check("Space r: the review ends with a note that stays: no issues, or N comments and ]r", function()
  with_review('{"verdict":"seconded","reason":"fine","add":[],"delete":[],"reopen":[]}', function(done)
    press(" r", 300)
    press("40G", 100)
    done()
    press("j", 200)
    expect(cursor_row_text():find "seconder: no issues", "no 'no issues' after a key: " .. cursor_row_text())
    expect(floats() == 0, floats() .. " popups opened")
  end)
  with_review(
    '{"verdict":"crs","reason":"bad","add":[{"line":3,"kind":"CR","text":"x_3 is wrong"},{"line":9,"kind":"CR-soon","text":"x_9 too"}],"delete":[],"reopen":[]}',
    function(done)
      require("seconder").result_ms = 300
      press(" r", 300)
      press("60G", 100)
      done()
      press("k", 200)
      local text = cursor_row_text()
      expect(text:find "seconder: 2 comments, ]r jumps to them", "no count and ]r hint: " .. text)
      wait(300)
      press("k", 200)
      expect(not cursor_row_text():find "seconder", "the result stayed after its time and a key: " .. cursor_row_text())
    end
  )
end)

-- ── Seconder: wiki rules, checklist, log, fix previews (2026-11-08) ───────
-- The wiki's review rules and Thomas's checklist go in the prompt, each CR a
-- rule drove ends with (wiki: page), every add/fixed/pushback/reopen/fix
-- goes to log.jsonl, and a CR-soon may carry a fix shown in grey that only
-- Alt+. applies. goose.ask is stubbed; the answer comes 50 ms after the ask.

local sec_log = vim.fn.stdpath "state" .. "/seconder/log.jsonl"
local SEC_RULES = vim.json.encode {
  generated = "2026-11-08",
  rules = {
    {
      id = "poly-compare",
      kind = "CR",
      langs = { "ocaml" },
      rule = "Don't compare records with polymorphic =.",
      cost = "Raises on functional values.",
      when = "always in OCaml.",
      page = "avoid-polymorphic-compare",
      url = "http://wiki.localhost/avoid-polymorphic-compare",
      sources = { { slug = "hn-16410738-ext", who = "Will Yager", date = "2018-09-07" } },
    },
    {
      id = "delete-dead-code",
      kind = "CR-soon",
      langs = { "any" },
      rule = "Delete code nothing calls.",
      cost = "Every reader keeps it in their head.",
      when = vim.NIL,
      page = "migrating-legacy-systems",
      url = "http://wiki.localhost/migrating-legacy-systems",
      sources = {},
    },
    {
      id = "py-only",
      kind = "CR",
      langs = { "python" },
      rule = "A Python-only rule.",
      cost = "Python cost.",
      when = vim.NIL,
      page = "python-page",
      url = "http://wiki.localhost/python-page",
      sources = {},
    },
  },
}

local function sec_lines(n)
  local lines = {}
  for i = 1, n do
    lines[i] = ("let x_%d = %d"):format(i, i)
  end
  return lines
end

-- Run fn(sec) with the sample rules, no checklist and an empty log; files
-- named in `made` are removed afterwards.
local function with_sec(fn)
  local sec = require "seconder"
  local saved = { sec.rules_path, sec.checklist_path }
  local made = { proj .. "/wiki-rules.json" }
  sec.rules_path, sec.checklist_path = made[1], proj .. "/no-checklist.md"
  vim.fn.writefile({ SEC_RULES }, made[1])
  vim.fn.delete(sec_log)
  local ok, err = pcall(fn, sec, made)
  sec.rules_path, sec.checklist_path = saved[1], saved[2]
  vim.cmd "stopinsert"
  vim.cmd "silent! edit! a.ml"
  for _, f in ipairs(made) do
    vim.fn.delete(f)
  end
  if not ok then
    error(err, 0)
  end
end

-- One review of `name` (opened with `lines` unless nil) answered with
-- `answer`; returns { system, prompt }.
local function sec_review(made, name, lines, answer)
  local g = require "goose"
  if lines then
    made[#made + 1] = proj .. "/" .. name
    vim.fn.writefile(lines, proj .. "/" .. name)
    vim.cmd("edit! " .. proj .. "/" .. name)
  end
  local saved, got = g.ask, {}
  g.ask = function(system, prompt, cb)
    got.system, got.prompt = system, prompt
    vim.defer_fn(function()
      got.done = true
      cb(answer)
    end, 50)
  end
  local ok, err = pcall(function()
    require("seconder").review()
    for _ = 1, 30 do
      if got.done then
        break
      end
      wait(100)
    end
    wait(100)
  end)
  g.ask = saved
  if not ok then
    error(err, 0)
  end
  expect(got.done, "the stubbed review never answered")
  return got
end

local NO_CRS = '{"verdict":"seconded","reason":"fine","add":[],"delete":[],"reopen":[]}'

local function sec_events()
  local out = {}
  for _, l in ipairs(vim.fn.filereadable(sec_log) == 1 and vim.fn.readfile(sec_log) or {}) do
    out[#out + 1] = vim.json.decode(l)
  end
  return out
end

check("Seconder wiki: rules for the file's language go in the prompt with source and page", function()
  with_sec(function(sec, made)
    local p = sec_review(made, "rev.ml", sec_lines(5), NO_CRS).prompt
    expect(p:find("Rules from the wiki (each names its source)", 1, true), "no wiki rules section:\n" .. p:sub(1, 600))
    local want = "[poly-compare] (CR) Don't compare records with polymorphic =. Cost: Raises on functional values. "
      .. "When: always in OCaml. — source: Will Yager, 2018-09-07; wiki: avoid-polymorphic-compare"
    expect(p:find(want, 1, true), "poly-compare not sent as\n" .. want)
    expect(p:find("[delete-dead-code] (CR-soon) Delete code nothing calls.", 1, true), "an `any` rule was left out")
    expect(not p:find("py-only", 1, true), "a Python rule went to an OCaml file")
    p = sec_review(made, "rev.py", { "x = 1" }, NO_CRS).prompt
    expect(p:find("[py-only]", 1, true) and p:find("[delete-dead-code]", 1, true), "the .py review lacks its rules")
    expect(not p:find("poly-compare", 1, true), "an OCaml rule went to a Python file")
    sec.rules_path = proj .. "/missing.json"
    p = sec_review(made, "rev.ml", nil, NO_CRS).prompt
    expect(not p:find("Rules from the wiki", 1, true), "a missing rules file still sent a rules section")
  end)
end)

check("Seconder wiki: Thomas's checklist is sent when the file exists", function()
  with_sec(function(sec, made)
    local p = sec_review(made, "rev.ml", sec_lines(5), NO_CRS).prompt
    expect(not p:find("Your own checklist", 1, true), "a checklist section without a checklist file")
    sec.checklist_path = proj .. "/checklist.md"
    made[#made + 1] = sec.checklist_path
    vim.fn.writefile({ "- Did you test the empty list?" }, sec.checklist_path)
    p = sec_review(made, "rev.ml", nil, NO_CRS).prompt
    expect(
      p:find("Your own checklist (from real review feedback):\n- Did you test the empty list?", 1, true),
      "checklist not in the prompt"
    )
  end)
end)

check("Seconder wiki: a CR a rule drove ends with (wiki: page), once", function()
  with_sec(function(_, made)
    local ans = vim.json.encode {
      verdict = "crs",
      reason = "r",
      delete = {},
      reopen = {},
      add = {
        { line = 2, kind = "CR", text = "x_2 = y compares records polymorphically.", rule = "poly-compare" },
        {
          line = 4,
          kind = "CR-soon",
          text = "x_4 is never used. (wiki: migrating-legacy-systems)",
          rule = "delete-dead-code",
        },
        { line = 5, kind = "CR", text = "x_5 overflows on max_int.", rule = vim.NIL },
      },
    }
    sec_review(made, "rev.ml", sec_lines(5), ans)
    local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    expect(
      text:find("CR claude: x_2 = y compares records polymorphically. (wiki: avoid-polymorphic-compare) *)", 1, true),
      "no wiki suffix added:\n" .. text
    )
    expect(
      text:find("x_4 is never used. (wiki: migrating-legacy-systems) *)", 1, true),
      "the model's suffix was lost:\n" .. text
    )
    expect(not text:find("(wiki: migrating-legacy-systems) (wiki:", 1, true), "suffix doubled:\n" .. text)
    expect(text:find("x_5 overflows on max_int. *)", 1, true), "a CR with no rule got a suffix:\n" .. text)
  end)
end)

check("Seconder wiki: the log gets add, fixed, pushback (with the reply) and reopen", function()
  with_sec(function(_, made)
    local ans = vim.json.encode {
      verdict = "crs",
      reason = "r",
      delete = {},
      reopen = {},
      add = {
        { line = 3, kind = "CR", text = "x_3 = y on records.", rule = "poly-compare" },
        { line = 6, kind = "CR-soon", text = "x_6 is dead.", rule = vim.NIL },
        { line = 9, kind = "CR", text = "x_9 overflows.", rule = vim.NIL },
      },
    }
    sec_review(made, "rev.ml", sec_lines(10), ans)
    -- Thomas answers the first and third with an XCR, as at Jane Street.
    local buf = vim.api.nvim_get_current_buf()
    for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if l:find("x_3 = y on records", 1, true) then
        vim.api.nvim_buf_set_lines(
          buf,
          i - 1,
          i,
          false,
          { (l:gsub("%(%* CR", "(* XCR"):gsub(" %*%)$", " thomas: they're ints here *)")) }
        )
      elseif l:find("x_9 overflows", 1, true) then
        vim.api.nvim_buf_set_lines(
          buf,
          i - 1,
          i,
          false,
          { (l:gsub("%(%* CR", "(* XCR"):gsub(" %*%)$", " thomas: can't happen *)")) }
        )
      end
    end
    sec_review(
      made,
      "rev.ml",
      nil,
      vim.json.encode {
        verdict = "crs",
        reason = "r",
        add = {},
        delete = { { id = 1, why = "pushback" }, { id = 2, why = "fixed" } },
        reopen = { { id = 3, text = "x_9 = max_int + 1 still wraps." } },
      }
    )
    local ev = sec_events()
    local kinds = vim.tbl_map(function(e)
      return e.event
    end, ev)
    expect(table.concat(kinds, ",") == "add,add,add,pushback,fixed,reopen", "events: " .. table.concat(kinds, ","))
    for _, e in ipairs(ev) do
      expect(e.file == "rev.ml", "file is " .. tostring(e.file))
      expect(tostring(e.ts):match "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d$", "ts is " .. tostring(e.ts))
    end
    expect(ev[1].rule == "poly-compare" and ev[1].kind == "CR", "add: " .. vim.inspect(ev[1]))
    expect(ev[1].text == "x_3 = y on records. (wiki: avoid-polymorphic-compare)", "add text: " .. ev[1].text)
    expect(ev[2].rule == vim.NIL, "a rule-less add logged rule " .. tostring(ev[2].rule))
    expect(ev[4].rule == "poly-compare" and ev[4].text == ev[1].text, "pushback lost its CR: " .. vim.inspect(ev[4]))
    expect(ev[4].reply == "thomas: they're ints here", "pushback reply: " .. tostring(ev[4].reply))
    expect(ev[5].kind == "CR-soon" and ev[5].text == "x_6 is dead.", "fixed: " .. vim.inspect(ev[5]))
    expect(
      ev[6].text == "x_9 = max_int + 1 still wraps." and tostring(ev[6].reply):find "can't happen",
      "reopen: " .. vim.inspect(ev[6])
    )
  end)
end)

check("Seconder wiki: plain-id deletes still remove the CR and log fixed", function()
  with_sec(function(_, made)
    local lines = sec_lines(4)
    table.insert(lines, 2, "(* CR claude: x_2 is wrong. *)")
    sec_review(made, "rev.ml", lines, '{"verdict":"seconded","reason":"ok","add":[],"delete":[1],"reopen":[]}')
    local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    expect(not text:find "CR claude", "a plain-id delete left the CR:\n" .. text)
    local ev = sec_events()
    expect(#ev == 1 and ev[1].event == "fixed" and ev[1].text == "x_2 is wrong.", "log: " .. vim.inspect(ev))
  end)
end)

check("Seconder wiki: a CR-soon fix shows in grey, Alt+. applies it, one u undoes, never by itself", function()
  with_sec(function(_, made)
    local orig = sec_lines(10)
    sec_review(
      made,
      "rev.ml",
      orig,
      vim.json.encode {
        verdict = "crs",
        reason = "r",
        delete = {},
        reopen = {},
        add = {
          {
            line = 5,
            kind = "CR-soon",
            text = "x_5 reads better as 50.",
            rule = vim.NIL,
            fix = { from = 5, to = 5, lines = { "let x_5 = 50" } },
          },
          -- A CR's fix is ignored: correctness stays the author's to think through.
          {
            line = 8,
            kind = "CR",
            text = "x_8 is wrong.",
            rule = vim.NIL,
            fix = { from = 8, to = 8, lines = { "let x_8 = 80" } },
          },
        },
      }
    )
    local buf = vim.api.nvim_get_current_buf()
    local function code()
      return vim.tbl_filter(function(l)
        return not l:find "CR claude" and not l:find "CR%-soon claude"
      end, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    end
    local reviewed = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    expect(vim.deep_equal(code(), orig), "the review changed code:\n" .. table.concat(reviewed, "\n"))
    local fns = vim.api.nvim_get_namespaces()["seconder.fix"]
    local ghosts = {}
    for _, m in ipairs(fns and vim.api.nvim_buf_get_extmarks(buf, fns, 0, -1, { details = true }) or {}) do
      for _, vl in ipairs(m[4].virt_lines or {}) do
        ghosts[#ghosts + 1] = { row = m[2], text = vl[1][1] }
      end
    end
    expect(#ghosts == 1 and ghosts[1].text == "let x_5 = 50", "ghost lines: " .. vim.inspect(ghosts))
    expect(reviewed[ghosts[1].row + 1]:find "CR%-soon claude: x_5", "the ghost is not under the CR-soon")
    wait(500)
    expect(vim.api.nvim_buf_get_lines(buf, 5, 6, false)[1] == "let x_5 = 5", "the fix applied itself")
    -- Alt+. away from the CR changes nothing (it opens code actions instead,
    -- stubbed here; the check "Alt+. away from a seconder fix" covers them).
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local code_action = vim.lsp.buf.code_action
    vim.lsp.buf.code_action = function() end
    press(super ".", 200)
    vim.lsp.buf.code_action = code_action
    expect(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), reviewed), "Alt+. on line 1 changed the file")
    vim.api.nvim_win_set_cursor(0, { ghosts[1].row + 1, 0 })
    press(super ".", 200)
    local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local want = vim.deepcopy(orig)
    want[5] = "let x_5 = 50"
    table.insert(want, 8, reviewed[9]) -- the x_8 CR stays
    expect(vim.deep_equal(after, want), "after Alt+.:\n" .. table.concat(after, "\n"))
    local ev = sec_events()
    expect(
      ev[#ev].event == "fix-accepted" and ev[#ev].text == "x_5 reads better as 50.",
      "log: " .. vim.inspect(ev[#ev])
    )
    press("u", 200)
    local undone = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    expect(vim.deep_equal(undone, reviewed), "one u left:\n" .. table.concat(undone, "\n"))
  end)
end)

-- ── Files changed on disk (2026-11-12) ────────────────────────────────────
-- "my editor dosent refresh until i click o it in herdr": a pane Thomas is
-- not in gets no FocusGained, BufEnter or key, so nothing ran checktime.

check("A file changed on disk reloads with no key or focus; one edited here is left alone", function()
  local inplace, renamed, edited = proj .. "/reload_a.ml", proj .. "/reload_b.ml", proj .. "/reload_c.ml"
  vim.fn.writefile({ "let a = 1" }, inplace)
  vim.fn.writefile({ "let b = 1" }, renamed)
  vim.fn.writefile({ "let c = 1" }, edited)
  vim.cmd("edit " .. vim.fn.fnameescape(inplace))
  local inplace_buf = api.nvim_get_current_buf()
  vim.cmd("vsplit " .. vim.fn.fnameescape(renamed))
  local renamed_buf = api.nvim_get_current_buf()
  vim.cmd("split " .. vim.fn.fnameescape(edited))
  local edited_buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(edited_buf, 0, -1, false, { "let c = 2 (* typed here *)" })
  -- Let the pause after the last key (CursorHold) pass: from here on no key,
  -- no focus change and no window change, as in a pane nobody is in.
  wait(vim.o.updatetime + 500)
  -- An agent saves all three: one in place, one as a new file renamed over
  -- the old (a new inode), and the one edited here too.
  vim.system({
    "sh",
    "-c",
    'printf "let a = 22\\n" >"$1"; printf "let b = 22\\n" >"$2.tmp" && mv "$2.tmp" "$2"; printf "let c = 22\\n" >"$3"',
    "sh",
    inplace,
    renamed,
    edited,
  }):wait()
  local function first(buf)
    return api.nvim_buf_get_lines(buf, 0, 1, false)[1]
  end
  local waited = 0
  while (first(inplace_buf) ~= "let a = 22" or first(renamed_buf) ~= "let b = 22") and waited < 2500 do
    wait(100)
    waited = waited + 100
  end
  expect(first(inplace_buf) == "let a = 22", "saved in place: still '" .. first(inplace_buf) .. "' after 2.5 s")
  expect(first(renamed_buf) == "let b = 22", "renamed over: still '" .. first(renamed_buf) .. "' after 2.5 s")
  expect(not vim.bo[inplace_buf].modified and not vim.bo[renamed_buf].modified, "a reloaded file reads as edited")
  expect(
    first(edited_buf) == "let c = 2 (* typed here *)" and vim.bo[edited_buf].modified,
    "the file edited here was replaced: '" .. first(edited_buf) .. "'"
  )
  local m = api.nvim_get_mode()
  expect(m.mode == "n" and not m.blocking, "a prompt is waiting (mode " .. m.mode .. ")")
end)

-- ── The test tools themselves ────────────────────────────────────────────

local tests_dir = vim.fn.stdpath "config" .. "/tests"

-- Run a tests/ script against a scratch folder that does not exist yet, with
-- stand-ins for tmux (logs its arguments, runs the command of a new session)
-- and nvim (logs TEST_ONLY, ends the run). Returns its output and the log.
local function run_tool(script, env)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/bin", "p")
  local function stand_in(name, body)
    local file = dir .. "/bin/" .. name
    vim.fn.writefile({ "#!/bin/sh", body }, file)
    vim.fn.setfperm(file, "rwxr-xr-x")
  end
  stand_in("tmux", [[echo "tmux $*" >>"$FAKE_LOG"; case "$*" in *new-session*) for c; do :; done; sh -c "$c" ;; esac]])
  stand_in("nvim", [[echo "nvim TEST_ONLY=$TEST_ONLY" >>"$FAKE_LOG"; echo DONE >>"$NVNEXT/results.txt"]])
  local log_file = dir .. "/log"
  local full_env = vim.tbl_extend("force", {
    NVNEXT = dir .. "/world",
    TMUX_SOCK = "tool-check",
    FAKE_LOG = log_file,
    PATH = dir .. "/bin:" .. vim.env.PATH,
  }, env or {})
  local result = vim.system(script, { cwd = dir, env = full_env, text = true }):wait(30000)
  local logged = vim.uv.fs_stat(log_file) and table.concat(vim.fn.readfile(log_file), "\n") or ""
  return result.stdout or "", logged
end

check("Test tools: check.sh passes TEST_ONLY as typed, a quote in it too", function()
  local name = "A project's session"
  local out, logged = run_tool({ tests_dir .. "/check.sh" }, { TEST_ONLY = name })
  expect(logged:find("nvim TEST_ONLY=" .. name, 1, true), "nvim got: " .. logged .. "\ncheck.sh said: " .. out)
end)

check("Test tools: live.sh starts when the scratch folder is new", function()
  local _, logged = run_tool { tests_dir .. "/live.sh" }
  expect(logged:find("nvim TEST_ONLY", 1, true), "nvim never started: " .. logged)
end)

check("Test tools: capture/all.sh starts when the output folder is new", function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.uv.fs_copyfile(tests_dir .. "/capture/all.sh", dir .. "/all.sh")
  vim.fn.setfperm(dir .. "/all.sh", "rwxr-xr-x")
  vim.fn.writefile({ "#!/bin/sh", 'mkdir -p "$2"; touch "$2/shot.png"' }, dir .. "/shoot.sh")
  vim.fn.setfperm(dir .. "/shoot.sh", "rwxr-xr-x")
  local out = run_tool({ dir .. "/all.sh", dir .. "/new/out" }, { ONLY = "new" })
  expect(out:find("new-glass: 1 shots", 1, true) and out:find("new-flat: 1 shots", 1, true), "all.sh said: " .. out)
end)

check("Test tools: open-time.sh uses the run's own tmux socket", function()
  local _, logged = run_tool(
    { tests_dir .. "/open-time.sh", "a.ml" },
    { N = "1", SETTLE = "0", TMUX_SOCK = "my-own-socket" }
  )
  expect(
    logged:find("tmux -L my-own-socket", 1, true) and not logged:find("nvnext-time", 1, true),
    "tmux got: " .. logged
  )
end)

check("Test tools: captures never reach the real WakaTime", function()
  local shoot = table.concat(vim.fn.readfile(tests_dir .. "/capture/shoot.sh"), "\n")
  expect(shoot:find("WAKATIME_HOME=$S/wakatime", 1, true), "shoot.sh leaves WAKATIME_HOME unset")
end)

check("Test tools: old-copy.sh makes the old config, without its WakaTime plugin", function()
  local result = vim.system({ tests_dir .. "/old-copy.sh" }, { text = true }):wait(30000)
  local made = vim.uv.fs_stat "/tmp/nvold/cfg/nvim/init.lua" ~= nil
  local waka = vim.uv.fs_stat "/tmp/nvold/cfg/nvim/lua/plugins/wakatime.lua" ~= nil
  vim.fn.delete("/tmp/nvold", "rf")
  expect(made, "no copy made: " .. (result.stderr or ""))
  expect(not waka, "the copy still has its WakaTime plugin")
end)

-- ── Speed budgets ─────────────────────────────────────────────────────────
-- Thomas's bar: an action answers within 50 ms, never over 100 ms. Each
-- budget is checked on the best of several tries, so a busy machine (these
-- checks run at nice 19) does not fail them, while a real slowdown, which
-- every try pays, does. Measured 2026-11-21 at normal priority: start to
-- the first key ~40 ms without a file, ~140 ms with an OCaml file (~50 ms of
-- it tree-sitter compiling OCaml's highlight query, Neovim's own cost);
-- every key below 1-15 ms.

---Best of `n` wall times (ms) of a child Neovim in this scratch world that
---quits as soon as it would take its first key.
local function start_ms(n, file)
  local best = math.huge
  for _ = 1, n do
    local argv = { tests_dir .. "/env.sh", "nvim", "--headless", "--cmd", "let g:no_restore = 1" }
    vim.list_extend(argv, { "-c", "lua vim.defer_fn(function() os.exit(0) end, 0)" })
    if file then
      argv[#argv + 1] = file
    end
    local t = vim.uv.hrtime()
    vim.system(argv, { cwd = proj }):wait(10000)
    best = math.min(best, (vim.uv.hrtime() - t) / 1e6)
  end
  return best
end

check("Speed: start to the first key within budget (no file 150 ms, OCaml file 250 ms)", function()
  local none, ml = start_ms(3), start_ms(3, "a.ml")
  expect(none <= 150, ("no file: %.0f ms (budget 150)"):format(none))
  expect(ml <= 250, ("a.ml: %.0f ms (budget 250)"):format(ml))
end)

---Best of `n` times (ms) from typing `keys` until Neovim has run them and
---redrawn; `setup` runs before each try.
local function key_ms(keys, n, setup)
  local best = math.huge
  for _ = 1, n do
    if setup then
      setup()
    end
    wait(150)
    local t0, took = vim.uv.hrtime(), nil
    _G.__speed_done = function()
      vim.cmd "redraw"
      took = (vim.uv.hrtime() - t0) / 1e6
    end
    api.nvim_input(keys .. "<Cmd>lua __speed_done()<CR>")
    wait_until(function()
      return took ~= nil
    end, 2000)
    best = math.min(best, took or math.huge)
  end
  return best
end

check("Speed: hot keys within budget (typing 16 ms, pane and tab keys 50 ms, saves 50-100 ms)", function()
  local slow = {}
  local function budget(name, ms, limit)
    if ms > limit then
      slow[#slow + 1] = ("%s %.0f ms (budget %d)"):format(name, ms, limit)
    end
  end
  vim.cmd "edit! a.ml"
  budget("Esc", key_ms("<Esc>", 5), 16)
  budget("j", key_ms("ggj", 5), 16)
  budget("typing a letter", key_ms("x", 5, function()
    vim.cmd "startinsert"
  end), 16)
  vim.cmd "stopinsert"
  vim.cmd "silent! edit! a.ml"
  vim.cmd "vsplit b.ml"
  budget("Alt+Left", key_ms(super "Left", 5, function()
    vim.cmd "wincmd l"
  end), 50)
  budget("Ctrl+Tab", key_ms("<C-Tab>", 5), 50)
  budget(":", key_ms(":", 5, function()
    api.nvim_input "<Esc>"
  end), 50)
  api.nvim_input "<Esc>"
  wait(100)
  budget("Alt+B", key_ms(super "b", 3, function()
    pcall(function()
      require("nvim-tree.api").tree.close()
    end)
  end), 50)
  reset()
  -- OCaml saves go through the loaded ocamlformat-rpc: a small file in a few
  -- ms (the command took ~10 ms to start), a 600-line one in ~40 ms of
  -- formatting work.
  budget(":w a.ml", key_ms(":w<CR>", 3, function()
    vim.cmd "normal! Go"
  end), 50)
  local long = {}
  for i = 1, 150 do
    vim.list_extend(long, { ("let f%d x ="):format(i), ("  let y = x + %d in"):format(i), "  if y > 10 then y * 2 else y - 1", ";;" })
  end
  vim.fn.writefile(long, proj .. "/long.ml")
  vim.cmd "silent! edit long.ml"
  budget(":w long.ml (600 lines)", key_ms(":w<CR>", 3, function()
    vim.cmd "normal! Go"
  end), 100)
  vim.cmd "silent! edit README.md"
  budget(":w README.md", key_ms(":w<CR>", 3, function()
    vim.cmd "normal! Go"
  end), 100)
  expect(#slow == 0, table.concat(slow, "; "))
end)

check("Format: OCaml saves go through a loaded ocamlformat, same text as the command", function()
  local messy = { "let f x =   x+1", "let  g = f   2" }
  vim.fn.writefile(messy, proj .. "/messy.ml")
  vim.cmd "silent! edit! messy.ml"
  wait(700) -- the server starts 0.5 s after an OCaml file opens
  local running = vim.system({ "pgrep", "-P", tostring(vim.fn.getpid()), "-x", "ocamlformat-rpc" }):wait()
  expect(running.code == 0, "no ocamlformat-rpc under this Neovim")
  local ocamlformat = require("tools").find "ocamlformat"
  local want = vim.system({ ocamlformat, "--profile=janestreet", "--name=" .. proj .. "/messy.ml", "--enable-outside-detected-project", "-" }, {
    stdin = table.concat(messy, "\n") .. "\n",
    cwd = proj,
    text = true,
  }):wait().stdout
  vim.cmd "write"
  local got = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n") .. "\n"
  expect(got == want, ("saved %s, the command gives %s"):format(vim.inspect(got), vim.inspect(want)))
end)

-- ── Runner ────────────────────────────────────────────────────────────────

co = coroutine.create(function()
  wait(800)
  -- Tests yank and paste: never let that reach the desktop's clipboard.
  if not (vim.g.clipboard and vim.g.clipboard.name == "test-memory") or vim.env.WAYLAND_DISPLAY then
    log "FAIL runner: the private test clipboard is not active; stopping"
    log "DONE"
    vim.cmd "qa!"
    return
  end
  for _, c in ipairs(checks) do
    if not only or c.name:find(only, 1, true) then
      local ok_reset, reset_err = pcall(reset)
      local ok, err = pcall(c.fn)
      if not ok_reset then
        log("FAIL " .. c.name .. ": reset failed: " .. tostring(reset_err))
      elseif ok then
        log("PASS " .. c.name)
      elseif tostring(err):find "^SKIP" then
        log("SKIP " .. c.name .. ": " .. tostring(err))
      else
        log("FAIL " .. c.name .. ": " .. tostring(err))
      end
    end
  end
  log "DONE"
  vim.cmd "qa!"
end)
coroutine.resume(co)
