-- OCaml: ocp-indent while typing, ocamlformat on save (lsp.lua), ocamllsp,
-- and dune in a terminal pane. Keys (OCaml files only):
--   <leader>oi  switch .ml / .mli; in a test without its own .mli, go to the
--               tested module's .mli (its .ml when it has none)
--   <leader>of  format now
--   <leader>ot  switch module / its test <leader>ob  dune build
--   <leader>ow  dune test -w, this folder <leader>op  dune promote, this file only
--   <leader>os  list the snippets (Tab previews, Enter types the trigger)
--   gt{motion} / gt on a selection / gtt   wrap in (fun () -> ...)
-- While a `-w` run is going, the status line's right side shows what dune
-- last said (M.watch): "dune building", "dune passed", "dune N errors".
local M = {}

local api = vim.api
local tools = require "tools"

-- Names for the Space keys Neovim's own OCaml plugin maps (runtime
-- ftplugin/ocaml.vim), by what they run.
local STOCK_KEYS = {
  ["<Plug>LUncomOn"] = "comment out the line (* *)",
  ["<Plug>LUncomOff"] = "uncomment the line",
  ["<Plug>BUncomOn"] = "comment out the selection (* *)",
  ["<Plug>BUncomOff"] = "uncomment the selection",
  ["<Plug>OCamlSwitchEdit"] = "switch .ml/.mli (stock)",
  ["<Plug>OCamlSwitchNewWin"] = "switch .ml/.mli in a split",
  ["<Plug>OCamlPrintType"] = "type from old .annot files (K is better)",
}

---ocp-indent with `args` on `input`, run from the folder `dir`: the
---project's .ocp-indent if it has one, else Jane Street style (the same rule
---as ocamlformat's --profile=janestreet), so no machine-wide file is needed.
function M.ocp_indent(dir, args, input)
  local ocp = tools.find "ocp-indent"
  if not ocp then
    return nil
  end
  dir = dir ~= "" and vim.fn.isdirectory(dir) == 1 and dir or nil
  local cmd = { ocp }
  if not vim.fs.find(".ocp-indent", { path = dir or vim.fn.getcwd(), upward = true })[1] then
    cmd[2] = "--config=JaneStreet"
  end
  return vim.system(vim.list_extend(cmd, args), { stdin = input, cwd = dir, text = true }):wait(2000)
end

---Indent of one line as ocp-indent computes it from the whole buffer.
function M.indent(lnum)
  local input = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n") .. "\n"
  local dir = vim.fs.dirname(api.nvim_buf_get_name(0))
  local result = M.ocp_indent(dir, { "--numeric", "--indent-empty", "--lines", lnum .. "-" .. lnum }, input)
  if not result or result.code ~= 0 then
    return -1
  end
  return tonumber(vim.trim(result.stdout or "")) or -1
end

local function use_ocp_indent(buf)
  if tools.find "ocp-indent" then
    vim.bo[buf].indentexpr = "v:lua.require'ocaml'.indent(v:lnum)"
  else
    -- The bundled indenter moves top-level `let` the wrong way. In `buf`,
    -- which by the scheduled second call may no longer be the current one.
    api.nvim_buf_call(buf, function()
      vim.opt_local.indentkeys:remove "0=let"
    end)
  end
end

---The .ocamlformat that applies to files in `dir`, read: nil without one,
---else `disable` (the project turns ocamlformat off) and its `margin` and
---`profile`, if set. Read here for the ruler and by lsp.lua for formatting.
---@return { disable: boolean, margin: string?, profile: string? }?
function M.ocamlformat_conf(dir)
  local path = vim.fs.find(".ocamlformat", { path = dir, upward = true })[1]
  if not path then
    return nil
  end
  local conf = { disable = false }
  for line in io.lines(path) do
    conf.disable = conf.disable or line:match "^%s*disable%s*=%s*true%s*$" ~= nil
    conf.margin = line:match "^%s*margin%s*=%s*(%d+)" or conf.margin
    conf.profile = line:match "^%s*profile%s*=%s*(%w+)" or conf.profile
  end
  return conf
end

---The column ocamlformat wraps at for this file: the project's `margin`, else
---its profile's width (Jane Street 90, every other profile 80). 90 without an
---.ocamlformat, where a save uses the Jane Street profile (lsp.lua). nil where
---the project turns ocamlformat off: nothing wraps there.
local function wrap_column(buf)
  local conf = M.ocamlformat_conf(vim.fs.dirname(api.nvim_buf_get_name(buf)))
  if not conf then
    return "90"
  end
  if conf.disable then
    return nil
  end
  return conf.margin or (conf.profile == "janestreet" and "90" or "80")
end

local function root(buf)
  return vim.fs.root(buf, { "dune-project", "dune-workspace" }) or vim.fs.root(buf, ".git") or vim.fn.getcwd()
end

local dune_buf -- the terminal of the last dune run

---The `-w` run's state for the status line (statusline.lua): nil when none
---is going, else "building", "passed" or dune's error count. Set from the
---job's output, so rendering the status line reads only this.
M.watch = nil

-- What dune -w prints, as the terminal gets it: a screen clear and "Done:
-- 87% (7/8, 1 left)" while it builds, then "Success, waiting for filesystem
-- changes..." or "Had 2 errors, waiting for filesystem changes..." (dune
-- 3.23), "Success" and "Had 2 errors" coloured. After an error it can print
-- Success and then Had 1 error, so the last one in the output wins.
local WATCH_SAYS = {
  { "\27%[2J", "building" },
  { "Done: %d", "building" },
  { "Success, waiting for filesystem changes", "passed" },
  { "Had (%d+) errors?, waiting for filesystem changes" },
}

---The state the last of dune's watch messages in `text` gives, or nil.
local function watch_state(text)
  local state, at = nil, 0
  for _, says in ipairs(WATCH_SAYS) do
    local init = 1
    while true do
      local s, e, n = text:find(says[1], init)
      if not s then
        break
      end
      if s > at then
        state, at = says[2] or tonumber(n), s
      end
      init = e + 1
    end
  end
  return state
end

---Run dune in a terminal pane below; `q` there closes it.
function M.dune(buf, args)
  local dune = tools.find "dune"
  if not dune then
    vim.notify("dune is not installed in the active opam switch", vim.log.levels.WARN)
    return
  end
  local panes = require "panes"
  panes.leave_zoom()
  -- The dune pane: the last one if it is still shown, else a new one below.
  -- Always a new empty buffer: a terminal job takes over the buffer it
  -- starts in, and the old run is stopped.
  local old = dune_buf
  local win
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if old and api.nvim_win_get_buf(w) == old then
      win = w
    end
  end
  if win then
    api.nvim_set_current_win(win)
    vim.cmd.enew()
  else
    vim.cmd "rightbelow 15new"
  end
  if old and api.nvim_buf_is_valid(old) then
    pcall(api.nvim_buf_delete, old, { force = true })
  end
  local term = api.nvim_get_current_buf()
  local watching = vim.tbl_contains(args, "-w")
  M.watch = watching and "building" or nil
  vim.cmd.redrawstatus()
  local tail = "" -- the end of the last output: a message can span two
  local top = root(buf)
  vim.fn.jobstart(vim.list_extend({ dune }, args), {
    term = true,
    cwd = top,
    on_stdout = watching and function(_, data)
      if term ~= dune_buf then
        return
      end
      -- Without colour codes: dune colours Success and Had N errors.
      local text = (tail .. table.concat(data, "\n")):gsub("\27%[[%d;]*m", "")
      tail = text:sub(-80)
      local state = watch_state(text)
      if state and state ~= M.watch then
        M.watch = state
        vim.cmd.redrawstatus()
      end
    end or nil,
    -- Stopped, or its pane closed (q wipes the buffer, which ends the job).
    -- A run that replaced this one already set its own state.
    on_exit = function()
      if term == dune_buf and M.watch then
        M.watch = nil
        vim.cmd.redrawstatus()
      end
      -- A plain build or test finished: open files check against its output.
      if not watching then
        require("lsp").recheck_ocaml(top)
      end
    end,
  })
  dune_buf = term
  vim.bo[dune_buf].buflisted = false
  -- dune reads no keys, so q can close the pane while it runs too.
  vim.keymap.set({ "n", "t" }, "q", "<Cmd>bwipeout!<CR>", { buffer = dune_buf, desc = "Close dune" })
  vim.cmd "startinsert"
end

---`path` relative to the dune root, or nil with a warning when it lies outside.
local function in_project(buf, path)
  local rel = vim.fs.relpath(root(buf), path)
  if not rel then
    vim.notify("This file is outside the dune project", vim.log.levels.WARN)
  end
  return rel
end

---Replace only the single expect hunk under the cursor from dune's staged
---correction, returning true if one matched. Instant and undoable with `u`.
local function promote_hunk(buf, top, rel)
  local tb
  for _, p in ipairs {
    vim.fs.joinpath(top, "_build", ".promotion-staging", rel),
    vim.fs.joinpath(top, "_build", "default", rel .. ".corrected"),
  } do
    local f = io.open(p, "rb")
    if f then
      tb = f:read "*a"
      f:close()
      break
    end
  end
  if not tb then
    return false
  end
  local a = api.nvim_buf_get_lines(buf, 0, -1, false)
  local ta = table.concat(a, "\n") .. (tb:sub(-1) == "\n" and "\n" or "")
  local indices = vim.text.diff(ta, tb, { result_type = "indices", algorithm = "histogram" })
  local row = api.nvim_win_get_cursor(0)[1]
  local b = vim.split(tb, "\n", { plain = true })
  if tb:sub(-1) == "\n" then
    b[#b] = nil
  end
  for _, h in ipairs(indices) do
    local sa, ca, sb, cb = unpack(h)
    local lo = ca == 0 and sa or sa
    local hi = ca == 0 and sa + 1 or sa + ca - 1
    if row >= lo and row <= hi then
      local repl = {}
      for i = sb, sb + cb - 1 do
        repl[#repl + 1] = b[i]
      end
      local s = ca == 0 and sa or sa - 1
      local e = ca == 0 and sa or sa - 1 + ca
      api.nvim_buf_set_lines(buf, s, e, false, repl)
      vim.notify "Promoted this expect hunk (:w to save, u to undo)"
      return true
    end
  end
  return false
end

---Promote the single expect hunk under the cursor when on one; otherwise run
---`dune promote` for this buffer's file only (never the whole repo).
function M.promote(buf)
  local file = in_project(buf, api.nvim_buf_get_name(buf))
  if not file then
    return
  end
  if promote_hunk(buf, root(buf), file) then
    return
  end
  M.dune(buf, { "promote", file })
end

local test_of_module

local function has_inline_tests(dir)
  local ok, lines = pcall(vim.fn.readfile, dir .. "/dune")
  if not ok then
    return false
  end
  for _, line in ipairs(lines) do
    if line:match "inline_tests" then
      return true
    end
  end
  return false
end

---`dune test -w` on this buffer's test folder: rerun on every save.
---From the root, runtest also ran sibling folders, such as the drills'
---hidden edge-case tests, and showed their diffs (2026-11-12).
---From a library file in lib/ whose dune has no inline_tests, watch the
---module's test folder instead so saves actually compile and test it.
function M.test(buf)
  local name = api.nvim_buf_get_name(buf)
  local top = root(buf)
  local cur_dir = vim.fs.dirname(name)
  local target_dir
  if has_inline_tests(cur_dir) then
    target_dir = cur_dir
  else
    local test_file = test_of_module(name, top)
    if test_file then
      target_dir = vim.fs.dirname(test_file)
    elseif has_inline_tests(top .. "/test") then
      target_dir = top .. "/test"
    end
  end
  if target_dir then
    local dir = in_project(buf, target_dir)
    if dir then
      M.dune(buf, { "test", dir, "-w" })
    end
  else
    local dir = in_project(buf, cur_dir)
    if dir then
      M.dune(buf, { "build", dir, "-w" })
    end
  end
end

-- Test file names, `%s` standing for the module: foo_test.ml, test_foo.ml,
-- and Iron's common/foo_unit_tests.ml. Longer endings come first so a
-- file's first match names its module.
local TEST_NAMES = { "%s_test", "test_%s", "%s_unit_tests", "%s_tests" }
local TEST_DIRS = { "test", "tests" }

---`dir` and the folders above it, up to and including `top` (the whole way
---up when `top` is not above it), nearest first.
local function up_to(dir, top)
  local dirs = { dir }
  for parent in vim.fs.parents(dir) do
    if dir == top then
      break
    end
    table.insert(dirs, parent)
    dir = parent
  end
  return dirs
end

---The module a test file at `path` is for, looking no higher than the
---project root `top`: for units/foo_test.ml (or test_foo, foo_unit_tests,
---foo_tests), foo.ml beside it (ocaml-drills), else foo.ml at the same
---place under the test folder's parent or under a folder beside it:
---test/foo_test.ml → lib/foo.ml, test/server/foo_test.ml → src/server/foo.ml
---(royalecode). Returns its .ml, or nil and the module the name gives.
local function module_of_test(path, top)
  local base = vim.fn.fnamemodify(path, ":t:r")
  local modules = {}
  for _, name in ipairs(TEST_NAMES) do
    modules[#modules + 1] = base:match("^" .. name:gsub("%%s", "(.+)") .. "$")
  end
  if #modules == 0 then
    return nil
  end
  local dir = vim.fs.dirname(path)
  local dirs = { dir }
  for _, test_dir in ipairs(up_to(dir, top)) do
    if test_dir ~= top and vim.tbl_contains(TEST_DIRS, vim.fs.basename(test_dir)) then
      local rel = vim.fs.relpath(test_dir, dir)
      rel = rel == "." and "" or "/" .. rel
      local up = vim.fs.dirname(test_dir)
      table.insert(dirs, up .. rel)
      for entry, kind in vim.fs.dir(up) do
        if kind == "directory" and up .. "/" .. entry ~= test_dir then
          local sibling = up .. "/" .. entry .. rel
          table.insert(dirs, sibling)
          if rel == "" then
            for sub, sub_kind in vim.fs.dir(sibling) do
              if sub_kind == "directory" and not sub:match "^%." and sub ~= "_build" then
                table.insert(dirs, sibling .. "/" .. sub)
              end
            end
          end
        end
      end
      break
    end
  end
  for _, d in ipairs(dirs) do
    for _, module in ipairs(modules) do
      if vim.uv.fs_stat(d .. "/" .. module .. ".ml") then
        return d .. "/" .. module .. ".ml"
      end
    end
  end
  return nil, modules[1]
end

---The test file for the module at `path`, the other way round from
---module_of_test: in a test or tests folder in or above the module's folder
---(lib/foo.ml → test/foo_test.ml, src/server/foo.ml → test/server/foo_test.ml),
---else beside it.
test_of_module = function(path, top)
  local dir = vim.fs.dirname(path)
  local base = vim.fn.fnamemodify(path, ":t:r")
  local dirs = {}
  for _, up in ipairs(up_to(dir, top)) do
    local rel = vim.fs.relpath(up, dir)
    for _, test in ipairs(TEST_DIRS) do
      if rel == "." then
        table.insert(dirs, up .. "/" .. test)
      else
        table.insert(dirs, up .. "/" .. test .. "/" .. rel)
        table.insert(dirs, up .. "/" .. test .. (rel:match "^[^/]+(/.+)$" or ""))
        table.insert(dirs, up .. "/" .. test)
      end
    end
  end
  table.insert(dirs, dir)
  for _, d in ipairs(dirs) do
    for _, name in ipairs(TEST_NAMES) do
      local file = d .. "/" .. name:format(base) .. ".ml"
      if vim.uv.fs_stat(file) then
        return file
      end
    end
  end
end

---Cycle foo.ml -> foo.mli -> foo_intf.ml -> foo.ml, skipping any file that
---does not exist. From a test file without its own .mli, go to the tested
---module's .mli, or its .ml when it has none ("space o i should go from test
---to mli", 2026-11-22): it used to stop at "No foo_test.mli".
function M.switch(buf)
  local name = api.nvim_buf_get_name(buf)
  local stem, idx
  if name:match "_intf%.ml$" then
    stem, idx = name:sub(1, -9), 3
  elseif name:match "%.mli$" then
    stem, idx = name:sub(1, -5), 2
  elseif name:match "%.ml$" then
    stem, idx = name:sub(1, -4), 1
  end
  local other
  if stem then
    local cycle = { stem .. ".ml", stem .. ".mli", stem .. "_intf.ml" }
    for step = 1, 2 do
      local candidate = cycle[(idx + step - 1) % 3 + 1]
      if vim.uv.fs_stat(candidate) then
        other = candidate
        break
      end
    end
  end
  if not other then
    local ml = module_of_test(name, root(buf))
    if ml then
      other = vim.uv.fs_stat(ml .. "i") and ml .. "i" or ml
    end
  end
  if other and vim.uv.fs_stat(other) then
    vim.cmd.edit(vim.fn.fnameescape(other))
  else
    local expected = stem and (idx == 2 and stem .. ".ml" or stem .. ".mli")
    vim.notify("No " .. (expected and vim.fn.fnamemodify(expected, ":t") or ".ml/.mli pair"))
  end
end

---Jump between a module and its test file: lib/foo.ml (or .mli) and
---test/foo_test.ml or test/test_foo.ml, and the other layouts in
---module_of_test. Took over <leader>ot from "dune test once", which
---<leader>ow covers (2026-11-21).
function M.switch_test(buf)
  local name = api.nvim_buf_get_name(buf)
  local top = root(buf)
  local other, module = module_of_test(name, top)
  other = other or test_of_module(name, top)
  if other then
    vim.cmd.edit(vim.fn.fnameescape(other))
  else
    local base = vim.fn.fnamemodify(name, ":t:r")
    vim.notify("No " .. (module and module .. ".ml for this test" or "test file for " .. base))
  end
end

---Operator (g@): wrap the text it covered in `(fun () -> ...)`, bcc32's
---`gt`. Whole lines are wrapped from their first non-blank to their end.
function M.wrap_thunk(kind)
  local first = api.nvim_buf_get_mark(0, "[")
  local last = api.nvim_buf_get_mark(0, "]")
  local srow, scol, erow, ecol = first[1] - 1, first[2], last[1] - 1, last[2]
  local end_line = api.nvim_buf_get_lines(0, erow, erow + 1, false)[1] or ""
  if kind == "line" then
    scol = #(api.nvim_buf_get_lines(0, srow, srow + 1, false)[1] or ""):match "^%s*"
    ecol = #end_line
  else
    -- `]` marks the start of the last character; take all of it.
    ecol = math.min(#end_line, ecol + #vim.fn.strcharpart(end_line:sub(ecol + 1), 0, 1))
  end
  api.nvim_buf_set_text(0, erow, ecol, erow, ecol, { ")" })
  api.nvim_buf_set_text(0, srow, scol, srow, scol, { "(fun () -> " })
end

function M.setup(buf)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  vim.bo[buf].expandtab = true
  vim.bo[buf].shiftwidth = 2
  vim.bo[buf].softtabstop = -1
  vim.opt_local.colorcolumn = wrap_column(buf) or ""
  use_ocp_indent(buf)
  -- Neovim's own indent/ocaml.vim runs after this and sets GetOCamlIndent();
  -- take indenting back after it.
  vim.schedule(function()
    if api.nvim_buf_is_valid(buf) then
      use_ocp_indent(buf)
    end
  end)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, desc = "OCaml: " .. desc })
  end
  map("<leader>oi", function()
    M.switch(buf)
  end, "cycle .ml/.mli/_intf.ml; from a test, its module's .mli")
  map("<leader>os", function()
    require("snippets").pick()
  end, "snippets")
  map("<leader>of", function()
    require("lsp").format_ocaml(buf)
  end, "format")
  map("<leader>ob", function()
    M.dune(buf, { "build" })
  end, "dune build")
  map("<leader>ot", function()
    M.switch_test(buf)
  end, "switch module/test file")
  map("<leader>ow", function()
    M.test(buf)
  end, "dune test this folder on every save")
  map("<leader>op", function()
    M.promote(buf)
  end, "dune promote this file")
  -- gt: stock "next tab page", which here only reaches an Alt+F or Space z zoom.
  local function thunk(motion)
    return function()
      vim.o.operatorfunc = "v:lua.require'ocaml'.wrap_thunk"
      return "g@" .. motion
    end
  end
  local wrap = { buffer = buf, expr = true, desc = "OCaml: wrap in (fun () -> ...)" }
  vim.keymap.set({ "n", "x" }, "gt", thunk "", wrap)
  vim.keymap.set(
    "n",
    "gtt",
    thunk "_",
    vim.tbl_extend("force", wrap, { desc = "OCaml: wrap the line in (fun () -> ...)" })
  )
  -- `*` typed between the pair mini.pairs made for `(` opens a comment:
  -- `(|)` becomes `(* | *)`, as VS Code's OCaml Platform does. Without this
  -- the comment read `(*|)`, closed by a stray `)` (2026-11-13).
  vim.keymap.set("i", "*", function()
    local line, col = api.nvim_get_current_line(), api.nvim_win_get_cursor(0)[2]
    if line:sub(col, col + 1) == "()" then
      return "*  *<C-g>U<Left><C-g>U<Left>"
    end
    return "*"
  end, { buffer = buf, expr = true, desc = "OCaml: (* opens a comment, closed with *)" })
  -- Neovim's own OCaml plugin adds Space keys with no name, so the key hints
  -- (mini.clue) listed them blank. Same keys, now named.
  for _, mode in ipairs { "n", "x" } do
    for _, m in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
      local desc = STOCK_KEYS[m.rhs]
      if desc and not m.desc then
        vim.keymap.set(mode, m.lhs, m.rhs, { buffer = buf, remap = true, desc = "OCaml: " .. desc })
      end
    end
  end
end

return M
