## Process-wide Lua configuration engine, plugin loader, and hook dispatcher.

import std/[algorithm, os, strutils, tables]

import ./lua/api
import ./lua/hostapi
import ./lua/prelude
import ./lua/vm
import ./mesh/types as meshTypes
export meshTypes
import ./storage
import ./types

type
  DecorConfig* = object
    exec*: string
    header*: string
    footer*: string
    dialog*: string
    empty*: string
    refreshMs*: int

  TuiKeyActionKind* = enum
    tkNone
    tkDisabled
    tkCommand
    tkOverlay
    tkMessage
    tkReload
    tkTab
    tkQuit

  TuiKeyAction* = object
    kind*: TuiKeyActionKind
    command*: string
    quiet*: bool
    title*: string
    content*: string
    message*: string
    tab*: string

  AppConfig* = object
    loaded*: bool
    configPath*: string
    loadedPlugins*: seq[string]
    codeRoot*: string
    vault*: string
    editor*: string
    namespace*: string
    defaultFlavour*: string
    serverUrl*: string
    serverToken*: string
    skillTargets*: seq[string]
    agentTools*: seq[string]
    sshUsername*: string
    sshKey*: string
    sshTimeoutMs*: int
    uiColors*: Table[string, string]
    tuiStartTab*: string
    tuiTabs*: seq[string]
    tuiColors*: Table[string, string]
    tuiIcons*: Table[string, string]
    decor*: DecorConfig
    machines*: seq[Machine]
    projects*: seq[Project]
    syncs*: seq[SyncTarget]
    meshSync*: DeskMeshConfig

var
  optNoConfig = false
  optNoPlugins = false
  vmReady = false
  vmGen = 0
  sharedVm: LuaVm
  cachedConfig: AppConfig

proc setConfigOptions*(noConfig, noPlugins: bool) =
  optNoConfig = noConfig
  optNoPlugins = noPlugins

proc configDisabled*(): bool =
  optNoConfig or getEnv("DESK_NO_CONFIG").len > 0

proc pluginsDisabled*(): bool =
  optNoPlugins or getEnv("DESK_NO_PLUGINS").len > 0

proc userConfigDir*(): string =
  let xdg = getEnv("XDG_CONFIG_HOME")
  let base = if xdg.len > 0: xdg else: getHomeDir() / ".config"
  base / "desk"

proc userConfigFile*(): string =
  userConfigDir() / "init.lua"

proc configRoots*(): seq[string] =
  let appDir = parentDir(getAppFilename())
  let candidates = @[
    appDir / ".." / "share" / "desk",
    dataRoot(),
    userConfigDir(),
  ]
  for candidate in candidates:
    let norm = candidate.normalizedPath()
    if dirExists(norm) and norm notin result:
      result.add(norm)

proc collectLuaFiles(dir: string): seq[string] =
  if not dirExists(dir):
    return
  for path in walkDirRec(dir, relative = false, skipSpecial = true):
    if path.endsWith(".lua"):
      result.add(path)
  result.sort()

proc packStartDirs(root: string): seq[string] =
  let packRoot = root / "pack"
  if not dirExists(packRoot):
    return
  var groups: seq[string]
  for kind, gpath in walkDir(packRoot):
    if kind == pcDir:
      groups.add(gpath)
  groups.sort()
  for group in groups:
    let startDir = group / "start"
    if not dirExists(startDir):
      continue
    var pkgs: seq[string]
    for kind, ppath in walkDir(startDir):
      if kind == pcDir:
        pkgs.add(ppath)
    pkgs.sort()
    result.add(pkgs)

proc addRuntimePaths(L: LuaState; roots: seq[string]) =
  for root in roots:
    if dirExists(root / "lua"):
      addPackagePath(L, root / "lua")
    for pkg in packStartDirs(root):
      if dirExists(pkg / "lua"):
        addPackagePath(L, pkg / "lua")

proc runPluginDir(vm: LuaVm; dir: string; loaded: var seq[string]) =
  for file in collectLuaFiles(dir):
    try:
      vm.runText(readFile(file), "@" & file)
      loaded.add(file)
    except CatchableError as err:
      stderr.writeLine("desk plugin: " & file & ": " & err.msg)

proc loadPlugins(vm: LuaVm; roots: seq[string]; after: bool;
    loaded: var seq[string]) =
  for root in roots:
    if after:
      runPluginDir(vm, root / "after" / "plugin", loaded)
    else:
      runPluginDir(vm, root / "plugin", loaded)
      for pkg in packStartDirs(root):
        runPluginDir(vm, pkg / "plugin", loaded)

proc readStringMap(L: LuaState; tbl: cint): Table[string, string] =
  result = initTable[string, string]()
  let at = lua_absindex(L, tbl)
  if lua_type(L, at) != LuaTTable:
    return
  for k in keysOf(L, at):
    discard lua_getfield(L, at, k.cstring)
    let v = toStr(L, -1).strip()
    if v.len > 0:
      result[k] = v
    lua_pop(L, 1)

proc readDecorTable(L: LuaState; tbl: cint; dst: var DecorConfig) =
  let at = lua_absindex(L, tbl)
  if lua_type(L, at) != LuaTTable:
    return
  let execVal = fieldStr(L, at, "exec", "")
  let headerVal = fieldStr(L, at, "header", "")
  let footerVal = fieldStr(L, at, "footer", "")
  let dialogVal = fieldStr(L, at, "dialog", "")
  let emptyVal = fieldStr(L, at, "empty", "")
  let refreshVal = fieldInt(L, at, "refresh_ms", -1)
  if execVal.len > 0: dst.exec = execVal
  if headerVal.len > 0: dst.header = headerVal
  if footerVal.len > 0: dst.footer = footerVal
  if dialogVal.len > 0: dst.dialog = dialogVal
  if emptyVal.len > 0: dst.empty = emptyVal
  if refreshVal >= 0: dst.refreshMs = refreshVal

proc parseHostSpec(spec: string): Host =
  let parts = spec.split(':')
  Host(
    ip: if parts.len > 0: parts[0] else: "",
    port: if parts.len > 1 and parts[1].len > 0: parts[1] else: "22",
    iface: if parts.len > 2 and parts[2].len > 0: parts[2] else: "local",
  )

proc readLuaHosts(L: LuaState; specIdx: cint): seq[Host] =
  let at = lua_absindex(L, specIdx)
  let single = fieldStr(L, at, "host", "")
  if single.len > 0:
    result.add(parseHostSpec(single))
  discard lua_getfield(L, at, "hosts")
  case lua_type(L, -1)
  of LuaTString:
    let raw = toStr(L, -1).strip()
    if raw.len > 0:
      result.add(parseHostSpec(raw))
  of LuaTTable:
    let n = lua_rawlen(L, -1).int
    for i in 1 .. n:
      discard lua_rawgeti(L, -1, i.LuaInteger)
      case lua_type(L, -1)
      of LuaTString:
        let raw = toStr(L, -1).strip()
        if raw.len > 0:
          result.add(parseHostSpec(raw))
      of LuaTTable:
        let ip = fieldStr(L, -1, "ip", "")
        let port = fieldStr(L, -1, "port", "22")
        let iface = fieldStr(L, -1, "iface", fieldStr(L, -1, "interface", "local"))
        if ip.len > 0:
          result.add(Host(ip: ip, port: port, iface: iface))
      else:
        discard
      lua_pop(L, 1)
  else:
    discard
  lua_pop(L, 1)

proc readMachinesFromLua(L: LuaState; deskIdx: cint): seq[Machine] =
  let at = lua_absindex(L, deskIdx)
  discard lua_getfield(L, at, "machines")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  let tbl = lua_gettop(L)
  var names = keysOf(L, tbl)
  names.sort()
  for name in names:
    discard lua_getfield(L, tbl, name.cstring)
    if lua_type(L, -1) == LuaTTable:
      let spec = lua_gettop(L)
      let rawKey = fieldStr(L, spec, "key", "")
      result.add(Machine(
        name: name,
        username: fieldStr(L, spec, "username", getEnv("USER", "root")),
        key: if rawKey.len > 0: expandTilde(rawKey) else: "",
        proxyJump: fieldStr(L, spec, "proxy_jump", ""),
        forwardAgent: fieldBool(L, spec, "forward_agent", false),
        tags: fieldStrSeq(L, spec, "tags"),
        hosts: readLuaHosts(L, spec),
      ))
    lua_pop(L, 1)
  lua_pop(L, 1)

proc readProjectsFromLua(L: LuaState; deskIdx: cint): seq[Project] =
  let at = lua_absindex(L, deskIdx)
  discard lua_getfield(L, at, "projects")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  let tbl = lua_gettop(L)
  var names = keysOf(L, tbl)
  names.sort()
  for name in names:
    discard lua_getfield(L, tbl, name.cstring)
    if lua_type(L, -1) == LuaTTable:
      let spec = lua_gettop(L)
      let rawPath = fieldStr(L, spec, "path", "")
      result.add(Project(
        name: name,
        path: if rawPath.len > 0: expandTilde(rawPath) else: "",
        machine: fieldStr(L, spec, "machine", ""),
        namespace: fieldStr(L, spec, "namespace", "default"),
        templateName: fieldStr(L, spec, "template", ""),
        description: fieldStr(L, spec, "description", ""),
        language: fieldStr(L, spec, "language", ""),
        framework: fieldStr(L, spec, "framework", ""),
        tags: fieldStrSeq(L, spec, "tags"),
      ))
    lua_pop(L, 1)
  lua_pop(L, 1)

proc readSyncsFromLua(L: LuaState; deskIdx: cint): seq[SyncTarget] =
  let at = lua_absindex(L, deskIdx)
  discard lua_getfield(L, at, "syncs")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  let tbl = lua_gettop(L)
  var names = keysOf(L, tbl)
  names.sort()
  for name in names:
    discard lua_getfield(L, tbl, name.cstring)
    if lua_type(L, -1) == LuaTTable:
      let spec = lua_gettop(L)
      let remotePath = fieldStr(L, spec, "remote",
          fieldStr(L, spec, "remote_path", ""))
      result.add(SyncTarget(
        name: name,
        project: fieldStr(L, spec, "project", ""),
        machine: fieldStr(L, spec, "machine", ""),
        iface: fieldStr(L, spec, "interface", fieldStr(L, spec, "iface", "")),
        remotePath: remotePath,
        direction: fieldStr(L, spec, "direction", "push"),
        delete: fieldBool(L, spec, "delete", false),
        exclude: fieldStrSeq(L, spec, "exclude"),
      ))
    lua_pop(L, 1)
  lua_pop(L, 1)

proc readMeshSyncFromLua(L: LuaState; deskIdx: cint): DeskMeshConfig =
  result = DeskMeshConfig(
    timeoutSec: 30,
    autoTrust: false,
  )
  let at = lua_absindex(L, deskIdx)
  discard lua_getfield(L, at, "sync")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  let syncIdx = lua_gettop(L)
  let tmo = fieldInt(L, syncIdx, "timeout", 30)
  if tmo > 0:
    result.timeoutSec = tmo
  result.trusted = fieldStrSeq(L, syncIdx, "trusted")
  result.only = fieldStrSeq(L, syncIdx, "only")
  result.autoTrust = fieldBool(L, syncIdx, "auto_trust", false)
  lua_pop(L, 1)

proc readAppConfig(L: LuaState; cfg: var AppConfig) =
  discard lua_getglobal(L, "desk")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  let deskIdx = lua_gettop(L)

  let rawCodeRoot = fieldStr(L, deskIdx, "code_root", "")
  if rawCodeRoot.len > 0:
    cfg.codeRoot = expandTilde(rawCodeRoot)
  let rawVault = fieldStr(L, deskIdx, "vault", "")
  if rawVault.len > 0:
    cfg.vault = expandTilde(rawVault)
  cfg.editor = fieldStr(L, deskIdx, "editor", "")
  cfg.namespace = fieldStr(L, deskIdx, "namespace", "")
  cfg.defaultFlavour = fieldStr(L, deskIdx, "default_flavour", "")

  discard lua_getfield(L, deskIdx, "server")
  if lua_type(L, -1) == LuaTTable:
    cfg.serverUrl = fieldStr(L, -1, "url", "")
    cfg.serverToken = fieldStr(L, -1, "token", "")
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "skills")
  if lua_type(L, -1) == LuaTTable:
    for item in fieldStrSeq(L, -1, "targets"):
      cfg.skillTargets.add(expandTilde(item))
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "agents")
  if lua_type(L, -1) == LuaTTable:
    cfg.agentTools = fieldStrSeq(L, -1, "tools")
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "ssh")
  if lua_type(L, -1) == LuaTTable:
    cfg.sshUsername = fieldStr(L, -1, "username", "")
    let k = fieldStr(L, -1, "key", "")
    if k.len > 0:
      cfg.sshKey = expandTilde(k)
    cfg.sshTimeoutMs = fieldInt(L, -1, "timeout_ms", 0)
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "ui")
  if lua_type(L, -1) == LuaTTable:
    discard lua_getfield(L, -1, "colors")
    cfg.uiColors = readStringMap(L, -1)
    lua_pop(L, 1)
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "tui")
  if lua_type(L, -1) == LuaTTable:
    let tuiIdx = lua_gettop(L)
    cfg.tuiStartTab = fieldStr(L, tuiIdx, "start_tab", "")
    cfg.tuiTabs = fieldStrSeq(L, tuiIdx, "tabs")
    discard lua_getfield(L, tuiIdx, "colors")
    cfg.tuiColors = readStringMap(L, -1)
    lua_pop(L, 1)
    discard lua_getfield(L, tuiIdx, "icons")
    cfg.tuiIcons = readStringMap(L, -1)
    lua_pop(L, 1)
    discard lua_getfield(L, tuiIdx, "decor")
    readDecorTable(L, -1, cfg.decor)
    lua_pop(L, 1)
  lua_pop(L, 1)

  discard lua_getfield(L, deskIdx, "decor")
  readDecorTable(L, -1, cfg.decor)
  lua_pop(L, 1)

  cfg.machines = readMachinesFromLua(L, deskIdx)
  cfg.projects = readProjectsFromLua(L, deskIdx)
  cfg.syncs = readSyncsFromLua(L, deskIdx)
  cfg.meshSync = readMeshSyncFromLua(L, deskIdx)
  lua_pop(L, 1)

proc initSharedVm() =
  if vmReady:
    return
  sharedVm = newLuaVm()
  sharedVm.run(DeskPrelude, "=[desk prelude]")
  registerHostApi(sharedVm.L)

  cachedConfig = AppConfig(
    loaded: true,
    uiColors: initTable[string, string](),
    tuiColors: initTable[string, string](),
    tuiIcons: initTable[string, string](),
  )

  if not configDisabled():
    let roots = configRoots()
    addRuntimePaths(sharedVm.L, roots)
    if not pluginsDisabled():
      loadPlugins(sharedVm, roots, after = false, cachedConfig.loadedPlugins)
    let cfgFile = userConfigFile()
    if fileExists(cfgFile):
      cachedConfig.configPath = cfgFile
      try:
        sharedVm.runText(readFile(cfgFile), "@" & cfgFile)
      except LuaError as err:
        stderr.writeLine("desk config: " & err.msg)
        quit(1)
    if not pluginsDisabled():
      loadPlugins(sharedVm, roots, after = true, cachedConfig.loadedPlugins)

  readAppConfig(sharedVm.L, cachedConfig)
  inc vmGen
  vmReady = true

proc configGeneration*(): int =
  vmGen

proc reloadAppConfig*() =
  {.cast(gcsafe).}:
    if vmReady:
      sharedVm.close()
      vmReady = false
    initSharedVm()

proc appConfig*(): AppConfig =
  {.cast(gcsafe).}:
    initSharedVm()
    cachedConfig

proc appConfigVm*(): LuaVm =
  {.cast(gcsafe).}:
    initSharedVm()
    sharedVm

proc mergeMachines*(stored: seq[Machine]): seq[Machine] =
  result = stored
  for item in appConfig().machines:
    var replaced = false
    for i in 0 .. result.high:
      if result[i].name == item.name:
        result[i] = item
        replaced = true
        break
    if not replaced:
      result.add(item)

proc mergeProjects*(stored: seq[Project]): seq[Project] =
  result = stored
  for item in appConfig().projects:
    var replaced = false
    for i in 0 .. result.high:
      let cur = result[i]
      if cur.name == item.name and cur.namespace == item.namespace and
          cur.machine == item.machine:
        result[i] = item
        replaced = true
        break
    if not replaced:
      result.add(item)

proc mergeSyncs*(stored: seq[SyncTarget]): seq[SyncTarget] =
  result = stored
  for item in appConfig().syncs:
    var replaced = false
    for i in 0 .. result.high:
      if result[i].name == item.name:
        result[i] = item
        replaced = true
        break
    if not replaced:
      result.add(item)

proc runOnList(listField, label: string; ctx: openArray[(string, string)]) =
  let vm = appConfigVm()
  let L = vm.L
  discard lua_getglobal(L, "desk")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return
  discard lua_getfield(L, -1, "on")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 2)
    return
  discard lua_getfield(L, -1, listField.cstring)
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 3)
    return
  let tbl = lua_gettop(L)
  for i in 1 .. lua_rawlen(L, tbl).int:
    discard lua_rawgeti(L, tbl, i.LuaInteger)
    if lua_type(L, -1) == LuaTFunction:
      let call = callWithContext(L, lua_gettop(L), ctx, 0)
      if not call.ok:
        stderr.writeLine("desk: " & label & " handler " & $i & ": " & call.err)
    lua_pop(L, 1)
  lua_pop(L, 3)

proc runSyncHooks*(ctx: openArray[(string, string)]) =
  runOnList("_sync", "on.sync", ctx)

proc runProjectAddHooks*(ctx: openArray[(string, string)]) =
  runOnList("_project_add", "on.project_add", ctx)

proc runTaskHooks*(ctx: openArray[(string, string)]) =
  runOnList("_task", "on.task", ctx)

proc parseKeyResult(L: LuaState; idx: cint): TuiKeyAction =
  let at = lua_absindex(L, idx)
  case lua_type(L, at)
  of LuaTString:
    let cmd = toStr(L, at).strip()
    if cmd.len > 0:
      return TuiKeyAction(kind: tkCommand, command: cmd)
  of LuaTTable:
    if fieldBool(L, at, "quit", false):
      return TuiKeyAction(kind: tkQuit)
    if fieldBool(L, at, "reload", false):
      return TuiKeyAction(kind: tkReload)
    let tab = fieldStr(L, at, "tab", "")
    if tab.len > 0:
      return TuiKeyAction(kind: tkTab, tab: tab)
    let cmd = fieldStr(L, at, "cmd", fieldStr(L, at, "command", ""))
    if cmd.len > 0:
      return TuiKeyAction(kind: tkCommand, command: cmd,
          quiet: fieldBool(L, at, "quiet", false))
    discard lua_getfield(L, at, "overlay")
    if lua_type(L, -1) == LuaTTable:
      let ovTitle = fieldStr(L, -1, "title", "Info")
      let ovContent = fieldStr(L, -1, "content", "")
      lua_pop(L, 1)
      return TuiKeyAction(kind: tkOverlay, title: ovTitle, content: ovContent)
    lua_pop(L, 1)
    let msg = fieldStr(L, at, "message", "")
    if msg.len > 0:
      return TuiKeyAction(kind: tkMessage, message: msg)
  else:
    discard
  TuiKeyAction(kind: tkNone)

proc dispatchTuiKey*(tabName, keyName: string;
    ctx: openArray[(string, string)]): TuiKeyAction =
  let vm = appConfigVm()
  let L = vm.L
  let base = lua_gettop(L)
  defer: lua_settop(L, base)

  discard lua_getglobal(L, "desk")
  if lua_type(L, -1) != LuaTTable:
    return
  discard lua_getfield(L, -1, "tui")
  if lua_type(L, -1) != LuaTTable:
    return
  discard lua_getfield(L, -1, "keys")
  if lua_type(L, -1) != LuaTTable:
    return
  let keysIdx = lua_gettop(L)

  var found = false
  let tabKey = tabName.toLowerAscii()
  if tabKey.len > 0:
    discard lua_getfield(L, keysIdx, tabKey.cstring)
    if lua_type(L, -1) == LuaTTable:
      discard lua_getfield(L, -1, keyName.cstring)
      if lua_type(L, -1) != LuaTNil:
        found = true
      else:
        lua_pop(L, 2)
    else:
      lua_pop(L, 1)

  if not found:
    discard lua_getfield(L, keysIdx, keyName.cstring)
    if lua_type(L, -1) != LuaTNil:
      found = true

  if not found:
    return

  case lua_type(L, -1)
  of LuaTBoolean:
    if lua_toboolean(L, -1) == 0:
      return TuiKeyAction(kind: tkDisabled)
  of LuaTString:
    let cmd = toStr(L, -1).strip()
    if cmd.len > 0:
      return TuiKeyAction(kind: tkCommand, command: cmd)
  of LuaTFunction:
    let call = callWithContext(L, lua_gettop(L), ctx, 1)
    if not call.ok:
      return TuiKeyAction(kind: tkMessage, message: "failed: key " & keyName &
          ": " & call.err)
    result = parseKeyResult(L, -1)
    if result.kind == tkNone:
      result = TuiKeyAction(kind: tkMessage, message: "")
  else:
    discard
