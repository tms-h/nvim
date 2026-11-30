-- Driven by tests/lsp-new-module.sh: open a file using a missing module, add
-- the module, build from the dune pane, read the diagnostics.
local out = {}
local function diags(buf)
  local t = {}
  for _, d in ipairs(vim.diagnostic.get(buf)) do
    t[#t + 1] = d.message:match "^[^\n]*"
  end
  return #t == 0 and "(none)" or table.concat(t, " | ")
end
vim.cmd.edit "bin/main.ml"
local buf = vim.api.nvim_get_current_buf()
vim.wait(15000, function()
  return vim.lsp.get_clients({ name = "ocamllsp", bufnr = buf })[1] ~= nil
end)
vim.wait(5000, function()
  return #vim.diagnostic.get(buf) > 0
end)
out[#out + 1] = "before build: " .. diags(buf)
vim.fn.writefile({ 'let x = "x"' }, "lib/extra.ml")
local ocaml = require "ocaml"
ocaml.dune(buf, { "build" })
vim.wait(20000, function()
  return #vim.diagnostic.get(buf) == 0
end)
out[#out + 1] = "after build, no edit: " .. diags(buf)
vim.fn.writefile(out, vim.env.REPRO_OUT)
vim.cmd "qa!"
