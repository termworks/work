## Palette and the state records the dashboard model carries.

import std/tables

import boba

import ../config
import ../types
import ./decor

type
  TuiPalette* = object
    primary*: Color
    ok*: Color
    warn*: Color
    bad*: Color
    tag*: Color
    muted*: Color
    text*: Color
    rowBg*: Color
    rowBgAlt*: Color
    rowBgSelected*: Color
    panelBg*: Color

let
  cPrimary* = extendedColor(141)
  cOk* = extendedColor(114)
  cWarn* = extendedColor(179)
  cBad* = extendedColor(203)
  cTag* = extendedColor(117)
  cMuted* = extendedColor(244)
  cText* = extendedColor(252)
  rowBg* = extendedColor(234)
  rowBgAlt* = extendedColor(235)
  rowBgSelected* = extendedColor(237)
  panelBg* = extendedColor(235)

proc pickColor(colors: Table[string, string]; key: string;
    fallback: Color): Color =
  if colors.hasKey(key):
    let parsed = parseColorToken(colors[key])
    if parsed.ok:
      return parsed.color
  fallback

proc tuiPalette*(): TuiPalette =
  var colors: Table[string, string]
  {.cast(gcsafe).}:
    colors = appConfig().tuiColors
  TuiPalette(
    primary: pickColor(colors, "primary", pickColor(colors, "accent",
        cPrimary)),
    ok: pickColor(colors, "ok", cOk),
    warn: pickColor(colors, "warn", cWarn),
    bad: pickColor(colors, "bad", cBad),
    tag: pickColor(colors, "tag", cTag),
    muted: pickColor(colors, "muted", cMuted),
    text: pickColor(colors, "text", cText),
    rowBg: pickColor(colors, "row_bg", rowBg),
    rowBgAlt: pickColor(colors, "row_bg_alt", rowBgAlt),
    rowBgSelected: pickColor(colors, "selected_bg", rowBgSelected),
    panelBg: pickColor(colors, "panel_bg", panelBg),
  )

type
  ViewState* = object
    section*: int
    cursor*: int
    scroll*: int
    filter*: string
    message*: string
    commandHistory*: seq[string]

  CommandResult* = object
    code*: int
    output*: string

  FormBuildResult* = object
    ok*: bool
    command*: string
    error*: string

  UiMode* = enum
    modeDashboard
    modeOverlay
    modePrompt

  PromptKind* = enum
    promptNone
    promptFilter
    promptCommand
    promptDeleteConfirm
    promptProjectName
    promptProjectPath
    promptProjectNamespace
    promptProjectLanguage
    promptProjectFramework
    promptProjectTags
    promptMachineName
    promptMachineUsername
    promptMachineKey
    promptMachineHost
    promptTemplateName
    promptTemplateDescription
    promptTemplatePath
    promptTemplateLanguage
    promptTemplateFramework
    promptTaskAdd
    promptSkillInstall

  DeskApp* = ref object of Model
    data*: DashboardData
    state*: ViewState
    decor*: DecorClient
    width*: int
    height*: int
    mode*: UiMode
    overlayTitle*: string
    overlayLines*: seq[string]
    overlayScroll*: int
    promptKind*: PromptKind
    promptTitle*: string
    promptValue*: string
    promptHistory*: seq[string]
    promptHistoryIndex*: int
    deleteCommandText*: string
    deleteItemName*: string
    formSectionTitle*: string
    formName*: string
    formPath*: string
    formNamespace*: string
    formLanguage*: string
    formFramework*: string
    formTags*: string
    formDescription*: string
    formUsername*: string
    formKey*: string
    formHost*: string
