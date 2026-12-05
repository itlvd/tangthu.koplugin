#!/bin/sh
# Runs the KOReader plugin behaviour tests in a throw-away container
# (LuaJIT, the interpreter KOReader uses, with lua-cjson). Without Docker:
#   luajit test/plugin_test.lua .
#   luajit test/stats_test.lua .
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
exec docker run --rm -v "$here:/src:ro" alpine:3.20 sh -c \
  'apk add -q luajit lua5.1-cjson >/dev/null && LUA_CPATH="/usr/lib/lua/5.1/?.so" luajit /src/test/plugin_test.lua /src \
   && luajit /src/test/stats_test.lua /src'
