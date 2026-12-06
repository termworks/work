## The bobabrew program: key handling, update, view, and entry point.

import std/[os, strutils]

import boba

import ../cliargs
import ../dashboard
import ../types
import ../util
import ./commands
import ./forms
import ./model
import ./render
import ./state

proc tuiHelp*() =
  echo """
Usage: work tui [--snapshot] [--command COMMAND]

Options:
  --snapshot         Print a non-interactive dashboard summary
  --command COMMAND  Run a work command through the TUI command runner
  -h, --help         Print help information

Tabs: Projects, Tasks, Docs, Agents, Skills, Rules, Templates, Machines, Rsync.

Keys:
  Left/Right, h/l, Tab, 1-9   Switch tabs
  s / x / o                   On Tasks: start, done, reopen the selected task
  p                           On Agents, Skills, Rules: pull / sync
  i                           On Skills: install from a git URL
  Up/Down, j/k                Move selection
  PageUp/PageDown             Move faster
  /                           Filter current view
  :                           Command palette; type any normal work command
  a                           Open add form for the current section
  d                           Delete selected item after confirmation
  Enter                       Show selected item details
  r                           Reload data
  ?                           Show this help in the TUI
  q, Esc, Ctrl-C              Quit
"""

proc showOverlay*(m: WorkApp; title, content: string) =
  m.mode = modeOverlay
  m.overlayTitle = title
  m.overlayLines = if content.len == 0: @[
      "No output."] else: content.splitLines()
  m.overlayScroll = 0

proc showPrompt*(m: WorkApp; kind: PromptKind; title, initial: string;
    history: seq[string] = @[]) =
  m.mode = modePrompt
  m.promptKind = kind
  m.promptTitle = title
  m.promptValue = initial
  m.promptHistory = history
  m.promptHistoryIndex = history.len

proc runAndOverlay*(m: WorkApp; command, titlePrefix: string) =
  let res = runCliCommand(command)
  m.data = loadDashboardData()
  m.state.message = if res.code == 0: "ok: " & command else: "failed: " & command
  m.showOverlay(titlePrefix & " (" & $res.code & ")", res.output)

proc runQuietly*(m: WorkApp; command: string) =
  ## A quick action: run it, reload, and say how it went on the status line, not in a dialog.
  if command.len == 0:
    return
  let before = selectedRow(m.data, m.state)
  let res = runCliCommand(command)
  m.data = loadDashboardData()
  # The list re-sorts (a started task moves up), so the cursor follows the item, not the row.
  if before.len >= 2:
    let rows = sectionRows(m.data, m.state)
    for i, row in rows:
      if row.len >= 2 and row[0] == before[0] and row[1] == before[1]:
        m.state.cursor = i
  var said = command
  for line in res.output.strip().splitLines():
    let text = line.strip()
    if text.len > 0 and (said == command or text.startsWith("✓") or
        text.startsWith("✗")):
      said = text
  m.state.message = (if res.code == 0: "ok: " else: "failed: ") & said

proc startAddForm*(m: WorkApp; section: DashboardSection) =
  m.formSectionTitle = section.title
  m.formName = ""
  m.formPath = ""
  m.formNamespace = ""
  m.formLanguage = ""
  m.formFramework = ""
  m.formTags = ""
  m.formDescription = ""
  m.formUsername = ""
  m.formKey = ""
  m.formHost = ""

  case section.title
  of "Projects":
    m.showPrompt(promptProjectName, section.title & " form · name", "")
  of "Machines":
    m.showPrompt(promptMachineName, section.title & " form · name", "")
  of "Templates":
    m.showPrompt(promptTemplateName, section.title & " form · name", "")
  of "Tasks":
    # One line, as the site's quick add: the selected task's project is offered first.
    let row = selectedRow(m.data, m.state)
    m.showPrompt(promptTaskAdd, "New task · @project text +plan !high",
        if row.len > 0: "@" & row[0] & " " else: "@")
  of "Skills":
    m.showPrompt(promptSkillInstall, "Install skill · git URL or owner/repo", "")
  of "Docs":
    m.showOverlay("Add a doc",
        "Write one on a project's Docs tab, or in a project:\n  work doc edit notes.md\n  work doc add ./design.png")
  of "Agents":
    m.showOverlay("Add an agent",
        "Make one on the Agents tab, or:\n  work agent new NAME ROLE\n  work agent edit NAME\nthen p to write it for every coding tool here.")
  of "Rules":
    m.showOverlay("Rules",
        "Edit standing instructions:\n  work rules edit\n  work rules edit --project NAME\nthen p to write them for every coding tool here.")
  of "Sync", "Rsync":
    m.showOverlay("Add rsync target",
        "Use the CLI — rsync targets need several fields:\n  work rsync add NAME --project P --machine M --remote PATH")
  else:
    m.showOverlay("Validation", "Unsupported form section: " & section.title)

proc finishForm*(m: WorkApp; built: FormBuildResult) =
  if built.ok:
    m.runAndOverlay(built.command, "Add result")
  elif built.error.len > 0:
    m.state.message = built.error
    m.showOverlay("Validation", built.error)
  else:
    m.mode = modeDashboard

proc acceptPrompt*(m: WorkApp; value: string) =
  let v = value.strip()
  case m.promptKind
  of promptFilter:
    m.state.filter = v
    m.state.cursor = 0
    m.state.scroll = 0
    m.mode = modeDashboard
  of promptCommand:
    let res = runCliCommand(v)
    if res.code == 0:
      m.state.commandHistory.add(v)
    m.data = loadDashboardData()
    m.state.message = if res.code == 0: "ok: " & v else: "failed: " & v
    m.showOverlay("Command result (" & $res.code & ")", res.output)
  of promptDeleteConfirm:
    if v == "yes":
      m.runAndOverlay(m.deleteCommandText, "Delete result")
    else:
      m.state.message = "delete cancelled"
      m.mode = modeDashboard
  of promptProjectName:
    m.formName = v
    m.showPrompt(promptProjectPath, m.formSectionTitle & " form · path",
        getCurrentDir())
  of promptProjectPath:
    m.formPath = v
    m.showPrompt(promptProjectNamespace, m.formSectionTitle &
        " form · namespace", "default")
  of promptProjectNamespace:
    m.formNamespace = v
    m.showPrompt(promptProjectLanguage, m.formSectionTitle &
        " form · language", "")
  of promptProjectLanguage:
    m.formLanguage = v
    m.showPrompt(promptProjectFramework, m.formSectionTitle &
        " form · framework", "")
  of promptProjectFramework:
    m.formFramework = v
    m.showPrompt(promptProjectTags, m.formSectionTitle &
        " form · tags comma-separated", "")
  of promptProjectTags:
    m.formTags = v
    m.finishForm(projectFormCommand(m.formName, m.formPath, m.formNamespace,
        m.formLanguage, m.formFramework, m.formTags))
  of promptMachineName:
    m.formName = v
    m.showPrompt(promptMachineUsername, m.formSectionTitle &
        " form · username", getEnv("USER", "user"))
  of promptMachineUsername:
    m.formUsername = v
    m.showPrompt(promptMachineKey, m.formSectionTitle & " form · key", "")
  of promptMachineKey:
    m.formKey = v
    m.showPrompt(promptMachineHost, m.formSectionTitle &
        " form · host IP[:PORT][:IFACE]", "127.0.0.1:22:local")
  of promptMachineHost:
    m.formHost = v
    m.finishForm(machineFormCommand(m.formName, m.formUsername, m.formKey,
        m.formHost))
  of promptTemplateName:
    m.formName = v
    m.showPrompt(promptTemplateDescription, m.formSectionTitle &
        " form · description", "")
  of promptTemplateDescription:
    m.formDescription = v
    m.showPrompt(promptTemplatePath, m.formSectionTitle & " form · path",
        getCurrentDir())
  of promptTemplatePath:
    m.formPath = v
    m.showPrompt(promptTemplateLanguage, m.formSectionTitle &
        " form · language", "")
  of promptTemplateLanguage:
    m.formLanguage = v
    m.showPrompt(promptTemplateFramework, m.formSectionTitle &
        " form · framework", "")
  of promptTemplateFramework:
    m.formFramework = v
    m.finishForm(templateFormCommand(m.formName, m.formDescription, m.formPath,
        m.formLanguage, m.formFramework))
  of promptTaskAdd:
    let words = v.splitWhitespace()
    if words.len < 2 or not words[0].startsWith("@") or words[0].len < 2:
      m.state.message = "failed: start with @project, then the task"
      m.mode = modeDashboard
    else:
      let project = quoteShell(words[0][1 .. ^1])
      let text = quoteShell(words[1 .. ^1].join(" "))
      m.runAndOverlay("todo add --project $1 $2" % [project, text], "New task")
  of promptSkillInstall:
    if v.len == 0:
      m.mode = modeDashboard
    else:
      m.runAndOverlay("skill install --all " & quoteShell(v), "Skill install")
  of promptNone:
    m.mode = modeDashboard

proc printable*(key: Key): string =
  if key.text.len > 0:
    return key.text
  if key.code == KeySpace:
    return " "
  ""

method update(m: WorkApp; msg: Msg): (Model, Cmd) =
  if msg of WindowSizeMsg:
    let ws = WindowSizeMsg(msg)
    if ws.width > 0:
      m.width = ws.width
    if ws.height > 0:
      m.height = ws.height
    clampViewport(m.state, m.data, m.height)
    return (Model(m), nil)

  if msg of KeyPressMsg:
    let key = KeyPressMsg(msg).key

    case m.mode
    of modeOverlay:
      if key.matchString("up", "k"):
        m.overlayScroll = overlayScroll(m.overlayScroll, m.overlayLines.len, -1)
      elif key.matchString("down", "j"):
        m.overlayScroll = overlayScroll(m.overlayScroll, m.overlayLines.len, 1)
      elif key.matchString("pgup"):
        m.overlayScroll = overlayScroll(m.overlayScroll, m.overlayLines.len, -10)
      elif key.matchString("pgdown"):
        m.overlayScroll = overlayScroll(m.overlayScroll, m.overlayLines.len, 10)
      elif key.matchString("home"):
        m.overlayScroll = 0
      elif key.matchString("end"):
        m.overlayScroll = max(0, m.overlayLines.high)
      elif key.matchString("esc", "enter", "q", "Q", "ctrl+c"):
        m.mode = modeDashboard
      return (Model(m), nil)

    of modePrompt:
      if key.matchString("esc", "ctrl+c"):
        m.mode = modeDashboard
      elif key.matchString("enter"):
        m.acceptPrompt(m.promptValue)
      elif key.matchString("backspace", "ctrl+h"):
        if m.promptValue.len > 0:
          m.promptValue.setLen(m.promptValue.len - 1)
      elif key.matchString("up"):
        if m.promptHistory.len > 0:
          m.promptHistoryIndex = max(0, m.promptHistoryIndex - 1)
          m.promptValue = m.promptHistory[m.promptHistoryIndex]
      elif key.matchString("down"):
        if m.promptHistory.len > 0:
          m.promptHistoryIndex = min(m.promptHistory.len,
              m.promptHistoryIndex + 1)
          m.promptValue = if m.promptHistoryIndex >=
              m.promptHistory.len: "" else: m.promptHistory[
                  m.promptHistoryIndex]
      else:
        m.promptValue.add(printable(key))
      return (Model(m), nil)

    of modeDashboard:
      if key.matchString("q", "Q", "esc", "ctrl+c"):
        return (Model(m), Quit)
      elif key.matchString("?"):
        m.showOverlay("Help", helpText())
      elif key.matchString("r", "R"):
        m.data = loadDashboardData()
        m.state.message = "reloaded"
      elif key.matchString("left", "h"):
        dec m.state.section
        m.state.cursor = 0
        m.state.scroll = 0
        m.state.filter = ""
      elif key.matchString("right", "l", "tab"):
        inc m.state.section
        m.state.cursor = 0
        m.state.scroll = 0
        m.state.filter = ""
      elif key.matchString("up", "k"):
        dec m.state.cursor
      elif key.matchString("down", "j"):
        inc m.state.cursor
      elif key.matchString("pgup"):
        dec m.state.cursor, rowCapacity(m.height)
      elif key.matchString("pgdown"):
        inc m.state.cursor, rowCapacity(m.height)
      elif key.matchString("1", "2", "3", "4", "5", "6", "7", "8", "9"):
        # Numbered by what is on screen rather than one branch per key: sections are data, and a
        # key that jumps to a section that does not exist should do nothing rather than blank the
        # view.
        for index in 0 .. 8:
          if key.matchString($(index + 1)) and index <= m.data.sections.high:
            m.state.section = index
            m.state.cursor = 0
            m.state.scroll = 0
            m.state.filter = ""
      elif key.matchString("/"):
        m.showPrompt(promptFilter, "Filter " & currentSection(m.data,
            m.state).title, m.state.filter)
      elif key.matchString(":"):
        m.showPrompt(promptCommand, "Run work command", "",
            m.state.commandHistory)
      elif key.matchString("a", "A"):
        m.startAddForm(currentSection(m.data, m.state))
      elif key.matchString("enter"):
        let row = selectedRow(m.data, m.state)
        let command = infoCommand(currentSection(m.data, m.state), row)
        if command.len > 0:
          let res = runCliCommand(command)
          m.showOverlay("Details (" & $res.code & ")", res.output)
      elif key.matchString("x", "X", "o", "O") and currentSection(m.data,
          m.state).title == "Tasks":
        let action = if key.matchString("x",
            "X"): "todo done" else: "todo reopen"
        m.runQuietly(taskCommand(currentSection(m.data, m.state), selectedRow(
            m.data, m.state), action))
      elif key.matchString("p", "P") and currentSection(m.data,
          m.state).title in ["Skills", "Agents", "Rules"]:
        let title = currentSection(m.data, m.state).title
        let cmd =
          if title == "Skills": "skill pull"
          elif title == "Agents": "agent pull"
          else: "rules pull"
        m.runQuietly(cmd)
      elif key.matchString("i", "I") and currentSection(m.data,
          m.state).title == "Skills":
        m.showPrompt(promptSkillInstall,
            "Install skill · git URL or owner/repo", "")
      elif key.matchString("s", "S"):
        # The TUI cannot hand its terminal to ssh, so this shows the command instead of pretending
        # to run it -- copyable, and honest about which machine it would reach.
        let section = currentSection(m.data, m.state)
        let row = selectedRow(m.data, m.state)
        if section.title == "Tasks":
          m.runQuietly(taskCommand(section, row, "todo start"))
        elif row.len >= 2 and section.title == "Projects":
          let res = runCliCommand("where " & quoteShell(row[0] & ":" & row[1]))
          m.showOverlay("Where " & row[1] & " is", res.output)
        elif row.len >= 1 and section.title == "Machines":
          let res = runCliCommand("ssh " & quoteShell(row[0]) & " --dry-run")
          m.showOverlay("Shell into " & row[0], res.output)
      elif key.matchString("d", "D", "delete"):
        let section = currentSection(m.data, m.state)
        let row = selectedRow(m.data, m.state)
        let command = deleteCommand(section, row)
        if command.len > 0:
          let itemLabel =
            if section.title in ["Projects", "Docs"] and row.len >= 2: row[1]
            elif section.title == "Tasks" and row.len >= 3: "#" & row[1] & " " &
                row[2]
            else: row[0]
          m.deleteCommandText = command
          m.deleteItemName = itemLabel
          m.showPrompt(promptDeleteConfirm, "Delete " & section.title &
              " item", "type yes to delete " & itemLabel)

  clampViewport(m.state, m.data, m.height)
  (Model(m), nil)

method view(m: WorkApp): View =
  let base = newStyle().padding(1, 2).render(dashboardBody(m))
  var content = base
  case m.mode
  of modeOverlay:
    content = overlay(base, modal(m.overlayTitle, m.overlayLines,
        m.overlayScroll, m.width, m.height), m.width, m.height)
  of modePrompt:
    content = overlay(base, promptModal(m.promptTitle, m.promptValue,
        m.width, m.height), m.width, m.height)
  of modeDashboard:
    discard

  result = newView(content)
  result.altScreen = true
  result.windowTitle = "work"

proc runTui*(argsIn: seq[string] = @[]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    tuiHelp()
    return

  let nonInteractiveCommand = popValue(args, ["--command", "--exec"])
  let snapshot = popFlag(args, ["--snapshot"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Unknown tui argument: " & args[0], 2)

  if nonInteractiveCommand.len > 0:
    let res = runCliCommand(nonInteractiveCommand)
    stdout.write(res.output)
    quit(res.code)

  let data = loadDashboardData()
  if snapshot:
    stdout.write(renderSnapshot(data))
    return

  discard newProgram(Model(WorkApp(data: data, state: ViewState(section: 0,
      cursor: 0, scroll: 0), width: 80, height: 24))).run()
