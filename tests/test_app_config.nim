import std/[os, strutils]

import boba
import test_support
import ../src/desk/config
import ../src/desk/tui/decor
import ../src/desk/tui/model

compileBinary()

block luaAppConfigCliAndPlugins:
  let base = "/tmp/desk-app-config"
  resetDir(base)
  let cfgHome = base / "config"
  let dataHome = base / "data"
  let deskCfg = cfgHome / "desk"
  let luaDir = deskCfg / "lua"
  let pluginDir = deskCfg / "plugin"
  let afterDir = deskCfg / "after" / "plugin"
  let packPluginDir = deskCfg / "pack" / "local" / "start" / "extra" / "plugin"
  let codeDir = base / "mycode"
  let projDir = base / "proj-alpha"
  createDir(luaDir)
  createDir(pluginDir)
  createDir(afterDir)
  createDir(packPluginDir)
  createDir(codeDir)
  createDir(projDir)

  writeFile(luaDir / "helper.lua", """
local M = {}
M.tag = "from-lua-module"
return M
""")

  writeFile(pluginDir / "01_base.lua", """
local desk = require("desk")
local helper = require("helper")
desk.namespace = "plugin-ns"
desk.machine("lua-lab", {
  username = "alice",
  hosts = { "10.0.0.42:2222:lan", { ip = "100.64.0.42", port = "22", iface = "netbird" } },
  tags = { helper.tag, "gpu" },
})
""")

  writeFile(pluginDir / "02_broken.lua", """
error("intentional plugin error")
""")

  writeFile(packPluginDir / "pack_mod.lua",
      """
local desk = require("desk")
desk.project("lua-proj", {
  path = """ & "\"" & projDir & "\"" & """,
  namespace = "custom-ns",
  language = "nim",
  description = "declared in pack plugin",
})
""")

  writeFile(deskCfg / "init.lua", """
local desk = require("desk")

desk.code_root = """ & "\"" & codeDir & "\"" & """
desk.namespace = "custom-ns"
desk.editor = "true"
desk.ui.colors.accent = "#88c0d0"
desk.tui.colors.primary = "#88c0d0"
desk.tui.icons.projects = "*"
desk.tui.start_tab = "machines"
desk.tui.tabs = { "machines", "projects" }
desk.decor = {
  exec = "pixy serve --stdio",
  header = "desk.header",
  footer = "desk.footer",
  refresh_ms = 250,
}

desk.rsync("lua-sync", {
  project = "lua-proj",
  machine = "lua-lab",
  remote = "/srv/lua-proj",
  exclude = { ".git" },
})

desk.on.project_add(function(ctx)
  print("PROJECT_HOOK_1 " .. ctx.name .. " " .. ctx.namespace)
end)
desk.on.project_add(function(ctx)
  error("hook2 boom")
end)
desk.on.project_add(function(ctx)
  print("PROJECT_HOOK_3 " .. ctx.path)
end)
""")

  writeFile(afterDir / "99_override.lua", """
local desk = require("desk")
desk.ssh.timeout_ms = 3333
""")

  let env = "HOME=" & quoteShell(base) & " XDG_CONFIG_HOME=" & quoteShell(
      cfgHome) & " XDG_DATA_HOME=" & quoteShell(dataHome) & " "
  let d = desk(env)

  let cfgPath = checked(d & "config path").strip()
  doAssert cfgPath == deskCfg / "init.lua", cfgPath

  let checkOut = checked(d & "config check")
  doAssert "custom-ns" in checkOut, checkOut
  doAssert "pixy serve --stdio" in checkOut, checkOut
  doAssert "1 from lua" in checkOut, checkOut
  doAssert "intentional plugin error" in checkOut, checkOut

  let mList = checked(d & "machine list --raw")
  doAssert "lua-lab\talice\t10.0.0.42\t2222\tlan" in mList, mList
  doAssert "lua-lab\talice\t100.64.0.42\t22\tnetbird" in mList, mList

  let mInfo = checked(d & "machine info lua-lab")
  doAssert "from-lua-module" in mInfo, mInfo

  let sshDry = checked(d & "ssh lua-lab --dry-run")
  doAssert "alice@10.0.0.42" in sshDry, sshDry

  let pList = checked(d & "project list --raw")
  doAssert "lua-proj\tcustom-ns\t" & projDir & "\tnim" in pList, pList

  let rList = checked(d & "rsync list --raw")
  doAssert "lua-sync\tlua-proj\tlua-lab\t/srv/lua-proj\tpush" in rList, rList

  let cloneDry = checked(d & "project clone owner/thing --dry-run")
  doAssert (codeDir / "github.com" / "owner" / "thing") in cloneDry, cloneDry

  let cloneOverride = checked("DESK_CODE_ROOT=/tmp/override-root " & d &
      "project clone owner/thing --dry-run")
  doAssert "/tmp/override-root/github.com/owner/thing" in cloneOverride, cloneOverride

  let added = checked(d & "project add hookdemo --path " & quoteShell(base))
  doAssert "PROJECT_HOOK_1 hookdemo custom-ns" in added, added
  doAssert "hook2 boom" in added, added
  doAssert "PROJECT_HOOK_3 " & base in added, added

  let snap = checked(d & "tui --snapshot")
  let machPos = snap.find("Machines:")
  let projPos = snap.find("Projects:")
  doAssert machPos >= 0 and projPos > machPos, snap
  doAssert "Tasks:" notin snap, snap

  let noCfgList = checked(d & "--no-config machine list --raw")
  doAssert "lua-lab" notin noCfgList, noCfgList

  let noPlugList = checked(d & "--no-plugins machine list --raw")
  doAssert "lua-lab" notin noPlugList, noPlugList

  let initDir = base / "init-scaffold"
  resetDir(initDir)
  let initEnv = "HOME=" & quoteShell(initDir) & " XDG_CONFIG_HOME=" &
      quoteShell(initDir / "cfg") & " XDG_DATA_HOME=" & quoteShell(
      initDir / "data") & " "
  discard checked(desk(initEnv) & "config init")
  doAssert fileExists(initDir / "cfg" / "desk" / "init.lua")
  discard checked(desk(initEnv) & "config check")

block inProcessKeyDispatchAndTheme:
  let base = "/tmp/desk-app-keys"
  resetDir(base)
  createDir(base / "cfg" / "desk")
  writeFile(base / "cfg" / "desk" / "init.lua", """
local desk = require("desk")
desk.tui.colors.primary = "#112233"
desk.tui.colors.ok = 42
desk.tui.keys["ctrl+s"] = "sync"
desk.tui.keys["x"] = false
desk.tui.keys.tasks["ctrl+t"] = function(ctx)
  return { overlay = { title = "Task", content = ctx.tab .. ":" .. ctx.selected_name } }
end
desk.tui.keys["ctrl+q"] = function() return { quit = true } end
""")
  putEnv("XDG_CONFIG_HOME", base / "cfg")
  putEnv("XDG_DATA_HOME", base / "data")
  setConfigOptions(false, false)
  reloadAppConfig()

  let pal = tuiPalette()
  doAssert pal.primary == trueColor(0x11, 0x22, 0x33)
  doAssert pal.ok == extendedColor(42)

  let globalCmd = dispatchTuiKey("Projects", "ctrl+s", [("tab", "projects")])
  doAssert globalCmd.kind == tkCommand and globalCmd.command == "sync"

  let disabled = dispatchTuiKey("Projects", "x", [("tab", "projects")])
  doAssert disabled.kind == tkDisabled

  let tabFn = dispatchTuiKey("Tasks", "ctrl+t",
      [("tab", "tasks"), ("selected_name", "ship it")])
  doAssert tabFn.kind == tkOverlay and tabFn.title == "Task" and
      tabFn.content == "tasks:ship it"

  let quitAct = dispatchTuiKey("Projects", "ctrl+q", [("tab", "projects")])
  doAssert quitAct.kind == tkQuit

block pixyDecorProtocolAndFallback:
  let mockScript = "/tmp/desk-mock-pixy.py"
  writeFile(mockScript, """import json, struct, sys
while True:
    hdr = sys.stdin.buffer.read(4)
    if len(hdr) < 4:
        break
    n = struct.unpack(">I", hdr)[0]
    req = json.loads(sys.stdin.buffer.read(n).decode("utf-8"))
    zone = req["select"][0]
    tab = req["context"]["values"]["tab"]
    resp = json.dumps({
        "ok": True,
        "output": {
            "runs": [
                {"text": f"[{zone}:{tab}]", "style": "bold fg:#aabbcc bg:235"}
            ]
        }
    }).encode("utf-8")
    sys.stdout.buffer.write(struct.pack(">I", len(resp)) + resp)
    sys.stdout.buffer.flush()
""")

  let client = newDecorClient(DecorConfig(
    exec: "python3 " & quoteShell(mockScript),
    header: "desk.header",
    refreshMs: 500,
  ))
  defer: closeDecor(client)

  let dctx = DecorContext(tab: "projects", title: "Projects", rowCount: 3)
  let rendered = client.renderZone("desk.header", 80, dctx)
  doAssert rendered.ok, "decor render failed"
  doAssert "[desk.header:projects]" in rendered.text, rendered.text

  let badClient = newDecorClient(DecorConfig(
    exec: "/nonexistent/pixy-binary",
    header: "desk.header",
  ))
  defer: closeDecor(badClient)
  let fallback = badClient.renderZone("desk.header", 80, dctx)
  doAssert not fallback.ok

echo "app config ok"
