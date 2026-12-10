## The parts of `desk.*` that have to reach the machine.
##
## A template that only declares what it is needs none of this. One that decides — "is nix here, and
## if not should I still write a flake.nix" — needs to ask, and these are the questions it can ask.
## Everything here is a read or a message; nothing runs a command on the template's behalf.

import std/[algorithm, os]

import ./api

proc argString(L: LuaState; idx: cint): string =
  var length: csize_t
  let text = lua_tolstring(L, idx, addr length)
  if text == nil: "" else: $text

proc deskHas(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.has("nix")` — is this command on $PATH.
  let name = argString(L, 1)
  let found = name.len > 0 and findExe(name).len > 0
  lua_pushboolean(L, if found: 1 else: 0)
  1

proc deskExists(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.exists(path)` — a file or a directory, either counts.
  let path = expandTilde(argString(L, 1))
  let found = path.len > 0 and (fileExists(path) or dirExists(path))
  lua_pushboolean(L, if found: 1 else: 0)
  1

proc deskExpand(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.expand(path)` — expand leading `~` to $HOME.
  let expanded = expandTilde(argString(L, 1))
  discard lua_pushlstring(L, expanded.cstring, expanded.len.csize_t)
  1

proc deskRead(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.read(path)` — read file contents as string, or nil if missing/unreadable.
  let path = expandTilde(argString(L, 1))
  if path.len == 0 or not fileExists(path):
    lua_pushnil(L)
    return 1
  try:
    let body = readFile(path)
    discard lua_pushlstring(L, body.cstring, body.len.csize_t)
  except CatchableError:
    lua_pushnil(L)
  1

proc deskLs(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.ls(dir)` — sorted entry basenames in `dir`, or an empty table.
  let dir = expandTilde(argString(L, 1))
  lua_createtable(L, 0, 0)
  if dir.len == 0 or not dirExists(dir):
    return 1
  var names: seq[string]
  try:
    for _, path in walkDir(dir):
      names.add(extractFilename(path))
  except CatchableError:
    return 1
  names.sort()
  for i, name in names:
    discard lua_pushlstring(L, name.cstring, name.len.csize_t)
    lua_seti(L, -2, (i + 1).LuaInteger)
  1

proc deskEnv(L: LuaState): cint {.cdecl.} =
  ## `desk.sys.env("NAME")` — the variable, or nil when it is unset. Nil rather than "" so an
  ## unset variable and an empty one can be told apart.
  let name = argString(L, 1)
  let value = if name.len > 0: getEnv(name) else: ""
  if value.len == 0 and not existsEnv(name):
    lua_pushnil(L)
  else:
    discard lua_pushlstring(L, value.cstring, value.len.csize_t)
  1

proc deskWarn(L: LuaState): cint {.cdecl.} =
  ## To stderr, so a template's warnings do not land in the middle of output being piped somewhere.
  stderr.writeLine("desk: " & argString(L, 1))
  0

proc deskInfo(L: LuaState): cint {.cdecl.} =
  echo argString(L, 1)
  0

proc registerHostApi*(L: LuaState) =
  ## Hang the host functions off the `desk` table the prelude just built.
  discard lua_getglobal(L, "desk")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return

  lua_createtable(L, 0, 6)
  lua_pushcclosure(L, deskHas, 0)
  lua_setfield(L, -2, "has")
  lua_pushcclosure(L, deskExists, 0)
  lua_setfield(L, -2, "exists")
  lua_pushcclosure(L, deskEnv, 0)
  lua_setfield(L, -2, "env")
  lua_pushcclosure(L, deskExpand, 0)
  lua_setfield(L, -2, "expand")
  lua_pushcclosure(L, deskRead, 0)
  lua_setfield(L, -2, "read")
  lua_pushcclosure(L, deskLs, 0)
  lua_setfield(L, -2, "ls")
  lua_setfield(L, -2, "sys")

  lua_createtable(L, 0, 3)
  lua_pushcclosure(L, deskExists, 0)
  lua_setfield(L, -2, "exists")
  lua_pushcclosure(L, deskRead, 0)
  lua_setfield(L, -2, "read")
  lua_pushcclosure(L, deskLs, 0)
  lua_setfield(L, -2, "ls")
  lua_setfield(L, -2, "fs")

  lua_pushcclosure(L, deskWarn, 0)
  lua_setfield(L, -2, "warn")
  lua_pushcclosure(L, deskInfo, 0)
  lua_setfield(L, -2, "info")
  lua_pop(L, 1)
