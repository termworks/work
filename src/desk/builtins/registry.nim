## The available templates, as declared by their own manifests, and the Lua state they came from.
##
## This replaces the compiled-in `BuiltinTemplates` array. The config is read once per process:
## every listing, apply and install in one command sees the same set, and the state stays open
## because placeholders and apply handlers are Lua functions called later, during an apply.

import ../config
import ../lua/vm
import ../templates/manifest
import ../types
import ../util
import ./paths

var
  cached: seq[TemplateSpec]
  loaded = false
  loadedGen = -1

proc ensureLoaded() =
  let vm = appConfigVm()
  let gen = configGeneration()
  if not loaded or loadedGen != gen:
    try:
      loadManifestsInto(vm, templateRoots())
    except LuaError as err:
      die("desk config: " & err.msg)
    cached = readSpecs(vm.L)
    loaded = true
    loadedGen = gen

proc builtinSpecs*(): seq[TemplateSpec] =
  ensureLoaded()
  cached

proc findBuiltinSpec*(name: string): int =
  ## Index into `builtinSpecs()`, or -1.
  result = -1
  let specs = builtinSpecs()
  for i, spec in specs:
    if spec.name == name:
      return i

proc configPlaceholders*(ctx: openArray[(string, string)]): seq[(string, string)] =
  ensureLoaded()
  placeholderOverrides(appConfigVm().L, ctx)

proc runConfigApplyHandlers*(ctx: openArray[(string, string)]) =
  ensureLoaded()
  runApplyHandlers(appConfigVm().L, ctx)

proc runTemplateChecks*(name: string;
    ctx: openArray[(string, string)]): tuple[ok: bool; reason: string] =
  ensureLoaded()
  runChecks(appConfigVm().L, name, ctx)

proc templateFileAllowed*(name: string; ctx: openArray[(string,
    string)]): bool =
  ensureLoaded()
  fileAllowed(appConfigVm().L, name, ctx)
