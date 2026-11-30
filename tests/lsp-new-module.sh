#!/bin/bash
# A module added to a built dune project: once Space o b's `dune build` has
# run, files using it must drop "Unbound module", with no edit and no :w
# (lsp.lua recheck_ocaml, sent from ocaml.lua's dune runs). `dune -w` needs
# no help: ocamllsp hears from it over Dune RPC.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OPAM=$HOME/.opam/default/bin
D=$(mktemp -d /tmp/lspnewmod.XXXX)
trap 'rm -rf "$D"' EXIT
cd "$D" && PATH=$OPAM:$PATH dune init project demo >/dev/null 2>&1 && cd demo || exit 1
echo 'let greet = "hi"' >lib/other.ml
echo 'let () = print_endline Demo.Extra.x' >bin/main.ml
PATH=$OPAM:$PATH dune build >/dev/null 2>&1 # built, but Extra is missing
unset TMUX
REPRO_OUT=$D/out.txt timeout 120 "$HERE/env.sh" nvim --headless --cmd 'let g:no_restore=1' \
  -c "luafile $HERE/lsp-new-module.lua" 2>/dev/null
cat "$D/out.txt"
if grep -q '^after build, no edit: (none)$' "$D/out.txt"; then echo "pass 1 fail 0"; else echo "pass 0 fail 1"; fi
