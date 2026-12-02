-- Language servers (built-in vim.lsp; each server's settings are in lsp/),
-- diagnostics, and format on save. Keys are Neovim's own: K hover, grn
-- rename, grr references, gra code action, gri implementation, grt type
-- definition, gO symbols, [d ]d diagnostics, <C-s> signature; plus gd
-- (keys.lua) and Alt+. quick fix (seconder.lua). ocamllsp also shows each
-- top-level let's type above it (code lens), and a failing expect test from
-- `dune test -w` as an error at its [%expect] with only the changed lines.
-- A non-exhaustive match names Alt+. Destruct, which writes the missing cases.
local M = {}

local api = vim.api
local tools = require "tools"

-- The servers configured in lsp/. Each starts only when its program (its
-- cmd's first word there) is installed, so a machine without one is silent
-- about it.
local SERVERS = { "ocamllsp", "rust_analyzer", "pyright", "ruff", "lua_ls" }

-- Look up a top-level [val <name>] and its preceding (** ... *) doc comment in
-- a sibling .mli (live buffer if loaded, else disk). Pure extraction is exposed
-- on M._mli_doc for headless tests.
local function mli_doc_from_lines(lines, name)
  local pat = "^val%s+" .. vim.pesc(name) .. "%f[^%w_']"
  local idx
  for i, line in ipairs(lines) do
    if line:match(pat) then
      idx = i
      break
    end
  end
  if not idx then
    return nil
  end
  local sig = { lines[idx] }
  for j = idx + 1, #lines do
    if lines[j]:match "^%s+%S" then
      sig[#sig + 1] = lines[j]
    else
      break
    end
  end
  local doc = {}
  if idx > 1 and lines[idx - 1]:match "%*%)%s*$" then
    local start
    for j = idx - 1, 1, -1 do
      if lines[j]:match "^%(%*%*" then
        start = j
        break
      elseif lines[j]:match "^%S" and not lines[j]:match "^%s" then
        break
      end
    end
    if start then
      for j = start, idx - 1 do
        local s = lines[j]:gsub("^%(%*%*%s*", ""):gsub("%s*%*%)%s*$", ""):gsub("^%s+", "")
        if s ~= "" then
          doc[#doc + 1] = s
        end
      end
    end
  end
  return sig, doc
end

M._mli_doc = mli_doc_from_lines

local function sibling_mli_lines(buf)
  local path = api.nvim_buf_get_name(buf)
  if path:sub(-3) ~= ".ml" then
    return nil
  end
  -- Skip qualified calls like Disk.create (ocamllsp already shows Disk.mli).
  local line = api.nvim_get_current_line()
  local col = api.nvim_win_get_cursor(0)[2] + 1
  local start = col
  while start > 1 and line:sub(start - 1, start - 1):match "[%w_']" do
    start = start - 1
  end
  if start > 1 and line:sub(start - 1, start - 1) == "." then
    return nil
  end
  local name = vim.fn.expand "<cword>"
  if name == "" then
    return nil
  end
  local mli = path .. "i"
  local mli_buf = vim.fn.bufnr(mli)
  local lines
  if mli_buf ~= -1 and api.nvim_buf_is_loaded(mli_buf) then
    lines = api.nvim_buf_get_lines(mli_buf, 0, -1, false)
  elseif vim.fn.filereadable(mli) == 1 then
    lines = vim.fn.readfile(mli)
  else
    return nil
  end
  local sig, doc = mli_doc_from_lines(lines, name)
  if not sig then
    return nil
  end
  local out = { "---", "*" .. vim.fn.fnamemodify(mli, ":t") .. "*", "```ocaml" }
  vim.list_extend(out, sig)
  out[#out + 1] = "```"
  if #doc > 0 then
    out[#out + 1] = ""
    vim.list_extend(out, doc)
  end
  return out
end

-- ocamllsp's plain hover on a record or variant value shows only the type's
-- name; its extended hover prints the whole definition. In a .ml buffer, also
-- append the matching val signature + doc comment from its sibling .mli.
local function ocaml_hover(client, buf)
  local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
  params.verbosity = 1
  local mli_extra = sibling_mli_lines(buf)
  client:request("ocamllsp/hoverExtended", params, function(err, result)
    local lines
    if not err and result and result.contents then
      local contents = result.contents
      if contents.kind == "plaintext" then
        contents = { kind = "markdown", value = "```ocaml\n" .. contents.value .. "\n```" }
      end
      lines = vim.lsp.util.convert_input_to_markdown_lines(contents)
    elseif not mli_extra then
      return vim.lsp.buf.hover()
    else
      lines = {}
    end
    if mli_extra then
      if #lines == 0 then
        -- Drop the leading separator when there is no LSP hover above it.
        vim.list_extend(lines, vim.list_slice(mli_extra, 2))
      else
        vim.list_extend(lines, mli_extra)
      end
    end
    vim.lsp.util.open_floating_preview(lines, "markdown", { focus_id = "ocaml_hover", max_width = 90 })
  end, buf)
end

-- ── Formatting ────────────────────────────────────────────────────────────
-- OCaml: ocamlformat with the project's .ocamlformat, else the Jane Street
-- profile; where the project turns ocamlformat off, ocp-indent re-indents.
-- Markdown: prettier. Dune files: dune format-dune-file. Everything else:
-- the language server's own formatter (ruff, rust-analyzer, lua_ls), if it
-- has one. Which languages format on save: FORMAT_ON_SAVE below.

---The whole buffer as one string, as a formatter reads it on stdin.
local function buffer_text(buf)
  return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
end

---Replace the buffer's text with a formatter's output.
local function apply_output(buf, stdout)
  local new = vim.split(stdout:gsub("\n$", ""), "\n", { plain = true })
  local a, b = buffer_text(buf), table.concat(new, "\n") .. "\n"
  if a == b then
    return
  end
  -- Change only the lines that differ, so marks and the view stay put.
  local hunks = vim.text.diff(a, b, { result_type = "indices", algorithm = "histogram" }) --[[@as integer[][] ]]
  for i = #hunks, 1, -1 do
    local sa, ca, sb, cb = unpack(hunks[i])
    local start = ca == 0 and sa or sa - 1
    api.nvim_buf_set_lines(buf, start, start + ca, false, vim.list_slice(new, sb, sb + cb - 1))
  end
end

---Run a formatter on the buffer's text (stdin) and take its output. When it
---fails (a syntax error, unbalanced parentheses), the buffer stays as typed
---and this returns false.
local function run_formatter(buf, args, cwd)
  local result = vim.system(args, { stdin = buffer_text(buf), cwd = cwd, text = true }):wait(5000)
  if result.code ~= 0 then
    return false
  end
  apply_output(buf, result.stdout)
  return true
end

---Re-indent with ocp-indent: leading spaces only, so a project that turns
---ocamlformat off still gets Jane Street indentation. `lines` ("X-Y",
---1-based) limits it to those lines; nil = the whole buffer.
local function indent_ocaml(buf, dir, lines)
  local result = require("ocaml").ocp_indent(dir, lines and { "--lines", lines } or {}, buffer_text(buf))
  if result and result.code == 0 then
    apply_output(buf, result.stdout)
  end
end

-- ocamlformat stays loaded between saves too (ocamlformat-rpc, from the same
-- install as ocamlformat). The command spends ~8 ms starting and reading its
-- config before it formats: a small file's save went from ~16 ms to ~5, a
-- 600-line one from ~45 to ~31 (the rest is formatting work). Its output
-- matched the command's byte for byte on 14 files, with and without a
-- .ocamlformat, and it fails where the command fails (syntax errors, a
-- version= mismatch) (2026-11-21). Started when an OCaml file opens; quits
-- after 10 idle minutes.
local rpc = { answers = {} }

---Stop a loaded formatter (`rpc` or `prettier` below), if one runs; the
---next save starts a fresh one.
local function stop(server)
  local proc = server.proc
  server.proc = nil
  if proc then
    pcall(proc.kill, proc, 15)
  end
end

---A canonical s-expression: strings are atoms, tables are lists.
local function csexp(x)
  if type(x) == "table" then
    local parts = {}
    for i, v in ipairs(x) do
      parts[i] = csexp(v)
    end
    return "(" .. table.concat(parts) .. ")"
  end
  return #x .. ":" .. x
end

---One whole s-expression in s from i: value and the index after it; nil
---while the rest has not arrived.
local function read_csexp(s, i)
  local c = s:sub(i, i)
  if c == "(" then
    local list = {}
    i = i + 1
    while s:sub(i, i) ~= ")" do
      local value
      value, i = read_csexp(s, i)
      if value == nil then
        return nil
      end
      list[#list + 1] = value
    end
    return list, i + 1
  end
  local colon = s:find(":", i, true)
  local n = colon and tonumber(s:sub(i, colon - 1))
  if not n or colon + n > #s then
    return nil
  end
  return s:sub(colon + 1, colon + n), colon + n + 1
end

---(Re)start the 10-minute idle countdown; at its end the server quits.
local function rpc_rest()
  rpc.idle = rpc.idle or vim.uv.new_timer()
  rpc.idle:start(600000, 0, function()
    stop(rpc)
  end)
end

---The running ocamlformat-rpc for this ocamlformat, started if needed; nil
---where there is none next to it (the command runs then).
local function ocamlformat_server(ocamlformat)
  local exe = ocamlformat and vim.fs.dirname(ocamlformat) .. "/ocamlformat-rpc"
  if rpc.proc and rpc.exe == exe then
    return rpc.proc
  end
  -- None runs, or it is another opam switch's (the project changed).
  stop(rpc)
  if not (exe and tools.find(exe)) then
    return nil
  end
  local pending = ""
  local proc
  local ok, started = pcall(vim.system, { exe }, {
    stdin = true,
    stdout = function(_, data)
      pending = pending .. (data or "")
      local value, next_i = read_csexp(pending, 1)
      while value ~= nil do
        rpc.answers[#rpc.answers + 1] = value
        pending = pending:sub(next_i)
        value, next_i = read_csexp(pending, 1)
      end
    end,
  }, function()
    if rpc.proc == proc then
      rpc.proc = nil
    end
  end)
  if not ok then
    return nil
  end
  proc = started
  rpc.proc, rpc.exe, rpc.answers, rpc.agreed = proc, exe, {}, false
  pcall(proc.write, proc, csexp { "Version", "v2" })
  rpc_rest()
  return proc
end

---The server's next answer, or nil when it quit or took over 5 s (then
---it is stopped; the next save starts a fresh one).
local function rpc_answer(server)
  -- Fast events only (its output, its exit), as vim.system():wait(): other
  -- queued work runs after the save, not inside it (a scheduled note
  -- inside `:silent w` was swallowed).
  vim.wait(5000, function()
    return #rpc.answers > 0 or rpc.proc ~= server
  end, nil, true)
  if #rpc.answers == 0 then
    stop(rpc)
    return nil
  end
  return table.remove(rpc.answers, 1)
end

---Format through the loaded ocamlformat: true when it formatted, false on a
---syntax error or a bad config (as the command's non-zero exit), nil when
---it could not answer or might answer differently (the command runs).
local function rpc_format(buf, ocamlformat, file, conf)
  -- The server skips .ocamlformat-ignore/-enable lists under "disable
  -- false", and reads no global ~/.config/ocamlformat: the command does both.
  local dir = vim.fs.dirname(file)
  local global = (vim.env.XDG_CONFIG_HOME or vim.fn.expand "~/.config") .. "/ocamlformat"
  if
    vim.uv.fs_stat(global)
    or vim.fs.find({ ".ocamlformat-ignore", ".ocamlformat-enable" }, { path = dir, upward = true })[1]
  then
    return nil
  end
  local server = ocamlformat_server(ocamlformat)
  if not server then
    return nil
  end
  if not rpc.agreed then
    local version = rpc_answer(server)
    if not (version and version[1] == "Version" and version[2] == "v2") then
      stop(rpc)
      return nil
    end
    rpc.agreed = true
  end
  -- As the command's flags: --enable-outside-detected-project (the server
  -- has no such flag; "disable false" does the same), and the Jane Street
  -- profile where there is no .ocamlformat.
  local config = { { "disable", "false" } }
  if not conf then
    table.insert(config, 1, { "profile", "janestreet" })
  end
  local sent = pcall(server.write, server, csexp { "Format", buffer_text(buf), { "Path", file }, { "Config", config } })
  local answer = sent and rpc_answer(server)
  rpc_rest()
  if not answer then
    return nil
  elseif answer[1] == "Format" and type(answer[2]) == "string" then
    apply_output(buf, answer[2])
    return true
  end
  return false
end

---ocamlformat on the whole buffer, or ocp-indent where it is off. `lines`
---("X-Y", 1-based): lines a tool just wrote; when the file does not parse
---(unfinished code elsewhere), those lines are still re-indented.
function M.format_ocaml(buf, lines)
  local ocamlformat = tools.find "ocamlformat"
  local file = api.nvim_buf_get_name(buf)
  local dir = vim.fs.dirname(file)
  -- The file's folder was moved or deleted on disk: running a formatter there
  -- throws ENOENT, which aborted the save with a stack trace on top of
  -- Neovim's own E212 (2026-11-12). The save cannot land anyway; skip.
  if vim.fn.isdirectory(dir) == 0 then
    return
  end
  local conf = require("ocaml").ocamlformat_conf(dir)
  if not ocamlformat or (conf and conf.disable) then
    indent_ocaml(buf, dir, lines)
    return
  end
  local formatted = rpc_format(buf, ocamlformat, file, conf)
  if formatted == nil then
    local args = { ocamlformat, "--name=" .. file, "--enable-outside-detected-project", "-" }
    if not conf then
      table.insert(args, 2, "--profile=janestreet")
    end
    formatted = run_formatter(buf, args, dir)
  end
  -- A syntax error: the file stays as typed (the error is in diagnostics).
  if not formatted and lines then
    indent_ocaml(buf, dir, lines)
  end
end

---ocamlformat-rpc loads while an OCaml file is open (lsp.setup).
function M.warm_ocamlformat()
  ocamlformat_server(tools.find "ocamlformat")
end

-- Prettier stays loaded between saves (tools/prettier/server.cjs, one per
-- Neovim). A fresh `prettier` spends ~170 ms starting node and loading itself
-- before it formats: a Markdown save took ~210 ms. The loaded one formats
-- in a few ms for a note, ~45 ms for a 375-line file, with the same options
-- and ignore files as the command. It starts in the background when a
-- Markdown file opens, and quits after 10 idle minutes.
local prettier = { answers = {}, next_id = 0 }

---The running prettier server, started if needed; nil where node or
---prettier's package folder can't be found (the command runs then).
local function prettier_server()
  if prettier.proc then
    return prettier.proc
  end
  local bin, node = tools.find "prettier", tools.find "node"
  -- The command is the package's bin/prettier.cjs, through links (Mason,
  -- Homebrew, npm).
  local pkg = bin and vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(bin) or bin))
  if not (node and pkg and vim.uv.fs_stat(pkg .. "/package.json")) then
    return nil
  end
  local partial = ""
  local proc
  local ok, started = pcall(vim.system, { node, vim.fn.stdpath "config" .. "/tools/prettier/server.cjs", pkg }, {
    stdin = true,
    -- One answer per line; a long one can come in pieces. (Not
    -- partial:match "[^\n]*$" for the rest: on a 26 KB answer that pattern
    -- backtracks from every position and took 1.2 s.)
    stdout = function(_, data)
      partial = partial .. (data or "")
      local from = 1
      for nl in partial:gmatch "()\n" do
        local decoded, answer = pcall(vim.json.decode, partial:sub(from, nl - 1))
        if decoded and type(answer) == "table" and answer.id then
          prettier.answers[answer.id] = answer
        end
        from = nl + 1
      end
      partial = partial:sub(from)
    end,
  }, function()
    if prettier.proc == proc then
      prettier.proc = nil
    end
  end)
  if not ok then
    return nil
  end
  proc = started
  prettier.proc = proc
  return proc
end

---Prettier for Markdown: lines up table pipes and tidies lists. Prose
---wrapping is left as typed (`--prose-wrap preserve`).
local function format_markdown(buf)
  local file = api.nvim_buf_get_name(buf)
  file = file ~= "" and file or "untitled.md"
  local server = prettier_server()
  if server then
    prettier.next_id = prettier.next_id + 1
    local id = prettier.next_id
    local request = { id = id, text = buffer_text(buf), filepath = file, cwd = vim.fn.getcwd() }
    local sent = pcall(server.write, server, vim.json.encode(request) .. "\n")
    -- Done when it answers, or when it has quit (idle, crashed). Fast
    -- events only, as rpc_answer.
    local answered = sent
      and vim.wait(5000, function()
        return prettier.answers[id] ~= nil or prettier.proc ~= server
      end, nil, true)
    local answer = prettier.answers[id]
    prettier.answers[id] = nil
    if answer then
      -- Not ok: a syntax error or a bad config; the file stays as typed.
      if answer.ok then
        apply_output(buf, answer.text)
      end
      return
    elseif answered or not sent then
      prettier.proc = nil -- it quit first: the command does this one
    else
      -- Stuck for 5 s, as long as the command was allowed: the file stays
      -- as typed, and the next save starts a fresh one.
      stop(prettier)
      return
    end
  end
  local command = tools.find "prettier"
  if command then
    run_formatter(buf, { command, "--stdin-filepath", file, "--prose-wrap", "preserve" })
  end
end

---dune format-dune-file for dune, dune-project and dune-workspace files.
local function format_dune(buf)
  local dune = tools.find "dune"
  if not dune then
    return
  end
  run_formatter(buf, { dune, "format-dune-file" })
end

-- ruff formats Python; pyright does not.
local function not_pyright(client)
  return client.name ~= "pyright"
end

-- Formatted on every save: OCaml (ocamlformat), Rust (rust-analyzer, which
-- runs rustfmt), Markdown (prettier, so tables line up) and dune files.
-- Every other language only on :Format, so a save never restyles a Lua,
-- Python or shell file.
local FORMAT_ON_SAVE = { ocaml = true, ocaml_interface = true, rust = true, markdown = true, dune = true }

function M.format(buf)
  buf = (buf == nil or buf == 0) and api.nvim_get_current_buf() or buf
  if require("library").is_library(buf) then
    return
  end
  local ft = vim.bo[buf].filetype
  if ft == "ocaml" or ft == "ocaml_interface" then
    M.format_ocaml(buf)
    return
  end
  if ft == "markdown" then
    format_markdown(buf)
    return
  end
  if ft == "dune" then
    format_dune(buf)
    return
  end
  local clients = vim.lsp.get_clients { bufnr = buf, method = "textDocument/formatting" }
  if #clients > 0 then
    vim.lsp.buf.format { bufnr = buf, timeout_ms = 3000, filter = not_pyright }
  end
end

---Format lines s..e (0-based, inclusive) that a tool just wrote (goose).
---Where a save formats the file (FORMAT_ON_SAVE), the whole file, as the
---next save would. Elsewhere, or with `only_lines` (other unfinished text in
---the file that a whole-file formatter could join onto code), only those
---lines: ocp-indent for OCaml, else the language server's range formatting
---where it has one, so the rest of a Lua or Python file is never restyled.
function M.format_lines(buf, s, e, only_lines)
  if vim.g.format_on_save == false or require("library").is_library(buf) then
    return
  end
  local ft = vim.bo[buf].filetype
  if ft == "ocaml" or ft == "ocaml_interface" then
    local lines = ("%d-%d"):format(s + 1, e + 1)
    if only_lines then
      indent_ocaml(buf, vim.fs.dirname(api.nvim_buf_get_name(buf)), lines)
    else
      M.format_ocaml(buf, lines)
    end
    return
  end
  if FORMAT_ON_SAVE[ft] and not only_lines then
    M.format(buf)
    return
  end
  local clients = vim.lsp.get_clients { bufnr = buf, method = "textDocument/rangeFormatting" }
  if #vim.tbl_filter(not_pyright, clients) == 0 then
    return
  end
  local last = api.nvim_buf_get_lines(buf, e, e + 1, false)[1] or ""
  vim.lsp.buf.format {
    bufnr = buf,
    timeout_ms = 3000,
    range = { start = { s + 1, 0 }, ["end"] = { e + 1, #last } },
    filter = not_pyright,
  }
end

-- A diagnostic's first line, cut with "…" where it would pass the window's
-- right edge after the code on its line.
local function fit_beside_code(diagnostic)
  local message = diagnostic.message:match "^[^\n]*"
  local win = api.nvim_get_current_win()
  if api.nvim_win_get_buf(win) ~= diagnostic.bufnr then
    return message
  end
  local info = vim.fn.getwininfo(win)[1]
  local line = api.nvim_buf_get_lines(diagnostic.bufnr, diagnostic.lnum, diagnostic.lnum + 1, false)[1] or ""
  -- Room after the code, the two spaces of spacing and the "● " prefix.
  local room = info.width - info.textoff - vim.fn.strdisplaywidth(line) - 5
  if vim.fn.strdisplaywidth(message) > room then
    message = vim.fn.strcharpart(message, 0, math.max(room - 1, 12)) .. "…"
  end
  return message
end

local QUICK_FIX = require("util").is_macos and "Cmd+." or "Alt+."

---ocamllsp's "this pattern-matching is not exhaustive" (warning 8) gets the
---key that writes the missing cases at the end of its first line. Destruct
---needs the cursor on a case's pattern: on the `match` keyword, where ]d
---lands, it wraps the whole match in a new one. When every case has a
---`when` guard the compiler can't see the guards cover everything, and
---Destruct has no constructors to add (an int match), so that message gets
---the real fix instead: make the last case unguarded.
function M.destruct_hint(diagnostics)
  return vim.tbl_map(function(d)
    if not d.message:find("pattern-matching is not exhaustive", 1, true) then
      return d
    end
    local first, rest = d.message:match "^([^\n]*)(.*)$"
    local hint = rest:find("All clauses in this pattern-matching are guarded", 1, true)
        and " guards are never checked for coverage: drop the `when` on the last case"
      or (" %s on a case's pattern (after a |): Destruct adds the missing cases"):format(QUICK_FIX)
    return vim.tbl_extend("force", d, { message = first .. hint .. rest })
  end, diagnostics)
end

local EXPECT_HEAD = ("expect test output differs (- expected, + got); %s Promote accepts it"):format(QUICK_FIX)

---A file's text, or nil when it can't be read.
local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read "*a"
  f:close()
  return text
end

---The changed blocks between dune's two files (`old` the test as built,
---`news` the places its .corrected may be), each as {line, s, e, lines}
---with -|/+| lines, or nil when a file is gone or they no longer differ.
local function hunks_from_files(old, news)
  local ta, tb = read_file(old), nil
  for _, new in ipairs(news) do
    tb = tb or read_file(new)
  end
  if not (ta and tb) then
    return nil
  end
  local indices = vim.text.diff(ta, tb, { result_type = "indices", algorithm = "histogram" }) --[[@as integer[][] ]]
  if #indices == 0 then
    return nil
  end
  local a, b = vim.split(ta, "\n", { plain = true }), vim.split(tb, "\n", { plain = true })
  local hunks = {}
  for _, h in ipairs(indices) do
    local sa, ca, sb, cb = unpack(h)
    local lines = { EXPECT_HEAD }
    for i = sa, sa + ca - 1 do
      lines[#lines + 1] = "-|" .. a[i]
    end
    for i = sb, sb + cb - 1 do
      lines[#lines + 1] = "+|" .. b[i]
    end
    -- A pure insertion (ca == 0) comes after line sa, shown on that line.
    hunks[#hunks + 1] = { line = math.max(sa - 1, 0), s = 0, e = 0, lines = lines }
  end
  return hunks
end

local MIXED_NOTE = "(!| is one changed line, its old and new words run together: colour told them apart)"

---patdiff's hunks from the message text: its `File "...", line N,
---characters a-b:` lines, then only the changed lines under each. A hunk
---with no changed line found keeps all its lines, so the float never shows
---the header alone.
local function hunks_from_message(rest)
  local hunks, cur = {}, nil
  for line in (rest .. "\n"):gmatch "([^\n]*)\n" do
    local lnum, s, e = line:match '^File "[^"]*", line (%d+), characters (%d+)%-(%d+)'
    if lnum then
      cur = { line = tonumber(lnum) - 1, s = tonumber(s), e = tonumber(e), lines = { EXPECT_HEAD }, all = {} }
      hunks[#hunks + 1] = cur
    elseif cur then
      cur.all[#cur.all + 1] = line
      if line:match "^[-+!]|" then
        cur.lines[#cur.lines + 1] = line
        cur.mixed = cur.mixed or line:match "^!|" ~= nil
      end
    end
  end
  for _, h in ipairs(hunks) do
    if #h.lines == 1 then
      vim.list_extend(h.lines, h.all)
    elseif h.mixed then
      h.lines[#h.lines + 1] = MIXED_NOTE
    end
  end
  return hunks
end

---A failing expect test reaches ocamllsp from `dune test -w` (Dune RPC) as
---one error on line 1: dune's `(cd _build/default && patdiff ... old new)`
---command, the diff's `------ old` / `++++++ new` header, then patdiff's
---hunks with the whole file around them, styles dropped. When dune's
---terminal has colour, patdiff runs without `-ascii` and shows a one-line
---change as a single `!|` line holding the old and new words together,
---told apart only by colour, so the text alone can't say what the test
---printed. Turn it into one error per changed block, on that block's line,
---with the header above and then only the changed lines, taken from a diff
---of the two files under `root`, or from the message's own hunks when
---those files can't be read. Dune 3.23 keeps `new` (the .corrected) not in
---_build/default but as `_build/.promotion-staging/<old>`. Other
---diagnostics pass as they are. `diagnostics` are LSP ones (0-based ranges).
function M.expect_diffs(diagnostics, root)
  local out = {}
  for _, d in ipairs(diagnostics) do
    local dir = d.message:match "^%(cd (%S+) &&" or "_build/default"
    local rest = d.message:gsub("^%(cd [^\n]*%)\n", "", 1)
    -- patdiff's header is ------/++++++, diff -u's ---/+++.
    local old, new = rest:match "^%-%-%-+ ([^\n]*)\n%+%+%++ ([^\n]*)"
    if d.source ~= "dune" or not old then
      out[#out + 1] = d
    else
      local hunks = root
          and hunks_from_files(vim.fs.joinpath(root, dir, old), {
            vim.fs.joinpath(root, dir, new),
            vim.fs.joinpath(root, dir:match "^[^/]+", ".promotion-staging", old),
          })
        or hunks_from_message(rest)
      if #hunks == 0 then
        -- Plain diff (no patdiff): no locations, so line 1 with the diff.
        out[#out + 1] = vim.tbl_extend("force", d, { message = EXPECT_HEAD .. "\n" .. rest })
      end
      for _, h in ipairs(hunks) do
        local range = { start = { line = h.line, character = h.s }, ["end"] = { line = h.line, character = h.e } }
        out[#out + 1] = vim.tbl_extend("force", d, { range = range, message = table.concat(h.lines, "\n") })
      end
    end
  end
  return out
end

-- ocamllsp started in a dune project before its first build reports "No
-- config found" and "Unbound module" (merlin has no build output to read),
-- and keeps reporting them after `dune build` or `dune test -w` until it
-- restarts. So when it attaches to a file whose folder has no merlin config
-- yet, watch for the one dune writes (_build/default/<folder>/.merlin-conf,
-- in plain and watch builds alike), give the build 3 s more to compile, and
-- restart it once. One stat each second, stopped after the restart or after
-- 30 minutes.
local watching = {} -- root -> true while a watch runs

local function restart_after_first_build(root, buf)
  local file = api.nvim_buf_get_name(buf)
  if not root or watching[root] or not vim.uv.fs_stat(root .. "/dune-project") then
    return
  end
  local rel = vim.fs.relpath(root, vim.fs.dirname(file))
  if not rel then
    return
  end
  local conf = root .. "/_build/default/" .. (rel == "." and "" or rel .. "/") .. ".merlin-conf"
  if vim.uv.fs_stat(conf) then
    return
  end
  watching[root] = true
  local timer = vim.uv.new_timer()
  local ticks, seen = 0, nil
  timer:start(1000, 1000, function()
    ticks = ticks + 1
    if not seen and vim.uv.fs_stat(conf) then
      seen = ticks
    end
    if (seen and ticks >= seen + 3) or ticks > 1800 then
      timer:stop()
      timer:close()
      vim.schedule(function()
        watching[root] = nil
        if ticks > 1800 then
          return
        end
        for _, client in ipairs(vim.lsp.get_clients { name = "ocamllsp" }) do
          if client.root_dir == root then
            vim.cmd "silent! lsp restart ocamllsp"
            return
          end
        end
      end)
    end
  end)
end

-- ocamllsp checks a file when it is opened, edited or saved. A `dune -w` run
-- also tells it when each build ends (Dune RPC), but a plain `dune build`
-- doesn't. So after adding a module (lib/risk.ml) and running Space o b, a
-- file using it kept "The module Risk is an alias for module Janus__Risk,
-- which is missing" until an edit or :w (2026-11-30). A didSave without
-- writing makes it check again against the fresh build; ocaml.lua sends it
-- when a plain dune run in its pane ends. Only buffers under `root`, the
-- project that was built. tests/lsp-new-module.sh
function M.recheck_ocaml(root)
  for _, client in ipairs(vim.lsp.get_clients { name = "ocamllsp" }) do
    for buf in pairs(client.attached_buffers) do
      if api.nvim_buf_is_loaded(buf) and vim.fs.relpath(root, api.nvim_buf_get_name(buf)) then
        client:notify("textDocument/didSave", { textDocument = { uri = vim.uri_from_bufnr(buf) } })
      end
    end
  end
end

-- One error, three causes: every redraw raised `Decoration provider "win"
-- (ns=nvim.lsp.codelens): ... pos.lua:145: Index out of bounds` whenever a
-- lens's range ended past the buffer's last line, because the code lens
-- converts the whole range with strict line reads. Two are Neovim 0.12 bugs
-- fixed on master, hit after a file was rewritten shorter on disk and
-- reloaded (:checktime, autoread; 2026-11-12): a reload changes the text but
-- not the buffer's LSP version, so lenses (and other answers) for the old
-- text still counted as current; and the code lens draws the last answer on
-- any row it has not drawn yet. As on master: a reload sets the version to
-- the new changedtick, and lenses draw only for the current version (marks
-- already drawn stay; the answer asked 200 ms after each change draws the
-- rest). The third is a server out of step with the buffer: after binary
-- text with NULs was pasted and undone (2026-11-13), ocamllsp's copy kept
-- 190 lines while the buffer had 17, so its lens for the current version
-- still ran to line 190. Such a lens is skipped until a sane answer comes.
local reload_tracked = {} -- buf -> true once its reloads bump the version

local function bump_version_on_reload(buf)
  if reload_tracked[buf] then
    return
  end
  reload_tracked[buf] = true
  api.nvim_buf_attach(buf, false, {
    on_reload = function(_, b)
      if vim.lsp.util.buf_versions[b] then
        vim.lsp.util.buf_versions[b] = api.nvim_buf_get_changedtick(b)
      end
    end,
    on_detach = function(_, b)
      reload_tracked[b] = nil
    end,
  })
end

local function codelens_current_text_only()
  require "vim.lsp.codelens"
  local Provider = require("vim.lsp._capability").all.codelens
  local on_win = Provider and Provider.on_win
  if not on_win then
    return
  end
  Provider.on_win = function(self, toprow, botrow)
    if self.version ~= vim.lsp.util.buf_versions[self.bufnr] then
      return
    end
    -- Only rows about to be drawn; a range may end at (last + 1, 0).
    local count = api.nvim_buf_line_count(self.bufnr)
    for _, state in pairs(self.client_state) do
      local rows = state.row_lenses
      for row = toprow, botrow do
        local lenses = rows[row]
        if lenses and self.row_version[row] ~= self.version then
          for i = #lenses, 1, -1 do
            local e = lenses[i].range["end"]
            if e.line > count or (e.line == count and e.character > 0) then
              table.remove(lenses, i)
            end
          end
          if #lenses == 0 then
            rows[row] = nil
          end
        end
      end
    end
    return on_win(self, toprow, botrow)
  end
end

function M.setup()
  codelens_current_text_only()
  for _, name in ipairs(SERVERS) do
    local cmd = (vim.lsp.config[name] or {}).cmd
    if type(cmd) == "table" and tools.find(cmd[1]) then
      vim.lsp.enable(name)
    end
  end

  vim.diagnostic.config {
    -- Each line's message at its end (as in the old config), cut to fit the
    -- window (it never runs off screen); the full text, wrapped, with
    -- <leader>d or ]d. Not redrawn while typing (update_in_insert).
    virtual_text = { spacing = 2, prefix = "●", format = fit_beside_code },
    underline = true,
    signs = {
      text = {
        [vim.diagnostic.severity.ERROR] = "●",
        [vim.diagnostic.severity.WARN] = "●",
        [vim.diagnostic.severity.INFO] = "●",
        [vim.diagnostic.severity.HINT] = "·",
      },
    },
    severity_sort = true,
    update_in_insert = false,
    float = { border = "rounded", source = "if_many", max_width = 90 },
    jump = {
      on_jump = function(_, bufnr)
        vim.diagnostic.open_float { bufnr = bufnr, scope = "cursor", focus = false }
      end,
    },
  }

  -- Every ocamllsp whose root holds a dune project hears that project's
  -- `dune build -w` (Dune RPC) and re-checks its own open copies after each
  -- build. One rooted above the project (a file outside any project) or one
  -- already restarted thus put errors on a buffer it doesn't track: errors of
  -- text long since fixed, back on every :w, or left forever when that
  -- server exits, since Neovim clears a server's marks only on its own
  -- buffers (2026-11-22). The server attached to the buffer reports the same
  -- build, so a loaded buffer takes ocamllsp's reports only from its own.
  local publish = vim.lsp.handlers["textDocument/publishDiagnostics"]
  vim.lsp.handlers["textDocument/publishDiagnostics"] = function(err, result, ctx, ...)
    local client = vim.lsp.get_client_by_id(ctx.client_id)
    if result and client and client.name == "ocamllsp" then
      local buf = vim.uri_to_bufnr(result.uri)
      if api.nvim_buf_is_loaded(buf) and not client.attached_buffers[buf] then
        return
      end
      local diagnostics = M.destruct_hint(M.expect_diffs(result.diagnostics, client.root_dir))
      result = vim.tbl_extend("force", result, { diagnostics = diagnostics })
    end
    return publish(err, result, ctx, ...)
  end

  local group = api.nvim_create_augroup("Lsp", { clear = true })
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      vim.bo[args.buf].omnifunc = "v:lua.MiniCompletion.completefunc_lsp"
      bump_version_on_reload(args.buf)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client and client.name == "ocamllsp" then
        restart_after_first_build(client.root_dir, args.buf)
        -- Each top-level let's inferred type on a grey line above it
        -- (ocamllsp's code lens, turned on in lsp/ocamllsp.lua).
        vim.lsp.codelens.enable(true, { bufnr = args.buf })
        vim.keymap.set("n", "K", function()
          ocaml_hover(client, args.buf)
        end, { buffer = args.buf, desc = "Hover (full type)" })
      end
    end,
  })
  api.nvim_create_autocmd("BufWritePre", {
    group = group,
    callback = function(args)
      if
        vim.g.format_on_save ~= false
        and vim.bo[args.buf].buftype == ""
        and FORMAT_ON_SAVE[vim.bo[args.buf].filetype]
      then
        M.format(args.buf)
      end
    end,
  })
  -- Prettier and ocamlformat load while a file of theirs is open, not on
  -- its first save; half a second later, so their start (~2 ms here) stays
  -- out of the file's opening. (Hover popups are Markdown too, but not
  -- files.)
  api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = { "markdown", "ocaml", "ocaml_interface" },
    callback = function(args)
      if
        vim.g.format_on_save ~= false
        and vim.bo[args.buf].buftype == ""
        and not require("library").is_library(args.buf)
      then
        vim.defer_fn(args.match == "markdown" and prettier_server or M.warm_ocamlformat, 500)
      end
    end,
  })
  api.nvim_create_user_command("Format", function()
    M.format(0)
  end, { desc = "Format this file" })
end

return M
