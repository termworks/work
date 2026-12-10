## Renders the header, tab bar, rows, modals, and overlays.

import std/[strutils, tables, times]

import boba
import boba/ansi/wrap
import boba/uv/styled

import ../config
from ../ui import ago
import ../types
import ./decor
import ./model
import ./state

proc dash*(s: string): string =
  if s.strip().len == 0 or s == "None":
    "—"
  else:
    s

proc cell*(bg, fg: Color; width: int; text: string; right = false;
    bold = false; italic = false): string =
  let w = max(width, 1)
  var st = newStyle().background(bg).foreground(fg).width(w)
  if right:
    st = st.align(alRight)
  if bold:
    st = st.bold
  if italic:
    st = st.italic
  st.render(truncate(text, w, "…"))

proc titleColor*(title: string): Color =
  let p = tuiPalette()
  case title
  of "Projects": p.primary
  of "Tasks": p.warn
  of "Machines": p.tag
  of "Templates": p.ok
  of "Skills": p.ok
  of "Agents": p.primary
  of "Rules": p.ok
  of "Docs": p.tag
  of "Sync", "Rsync": p.tag
  else: p.primary

proc sectionIcon*(title: string): string =
  var icons: Table[string, string]
  {.cast(gcsafe).}:
    icons = appConfig().tuiIcons
  let key = title.toLowerAscii()
  if icons.hasKey(key) and icons[key].len > 0:
    return icons[key]
  case title
  of "Projects": "◆"
  of "Tasks": "○"
  of "Machines": "●"
  of "Templates": "◇"
  of "Skills": "✦"
  of "Agents": "☺"
  of "Rules": "✓"
  of "Docs": "▤"
  of "Sync", "Rsync": "⇄"
  else: "•"

proc dueText(due, state: string): string =
  ## Plain words for a due date; the row colours it.
  if due.len == 0 or state == "done":
    return ""
  try:
    let today = parse(now().utc.format("yyyy-MM-dd"), "yyyy-MM-dd", utc())
    let days = (parse(due, "yyyy-MM-dd", utc()) - today).inDays
    if days < 0: "overdue " & $(-days) & "d"
    elif days == 0: "due today"
    elif days <= 3: "due in " & $days & "d"
    else: "due " & due
  except CatchableError:
    "due " & due

proc rowParts*(section: DashboardSection; row: seq[string]): tuple[
    name, right, meta, desc: string] =
  let title = section.title
  result.name = if row.len > 0: row[0] else: ""
  case title
  of "Projects":
    # [machine, name, path, language] -- the project is the name, the machine is where it is.
    result.name = if row.len > 1: row[1] else: ""
    result.right = if row.len > 3: dash(row[3]) else: "—"
    result.meta = "on " & (if row.len > 0: dash(row[0]) else: "—")
    result.desc = if row.len > 2: dash(row[2]) else: "—"
  of "Tasks":
    # [project, number, title, state, priority, plan, due, updated]
    if row.len < 8:
      return
    result.name = row[2]
    let due = dueText(row[6], row[3])
    result.right = if due.len > 0: due elif row[4] == "high" and row[3] !=
        "done": "high" else: row[3]
    result.meta = "@" & row[0] & "  #" & row[1] & (if row[5].len > 0: "  +" &
        row[5] else: "")
    result.desc = (if row[4] != "normal": row[4] & " priority  ·  " else: "") &
        "updated " & ago(row[7])
  of "Machines":
    # [name, user, addresses, projects, os]
    result.right = (if row.len > 3: row[3] else: "0") & " projects"
    result.meta = if row.len > 2: dash(row[2]) else: "—"
    result.desc = (if row.len > 4: dash(row[4]) else: "—") & "  ·  " &
        (if row.len > 1: dash(row[1]) else: "—")
  of "Templates":
    result.right = if row.len > 3: dash(row[3]) else: "—"
    result.meta = if row.len > 1: dash(row[1]) else: "—"
    result.desc = if row.len > 2: dash(row[2]) else: "—"
  of "Docs":
    # [project, path, size, updated]
    if row.len < 4:
      return
    result.name = row[1]
    result.right = row[2] & " B"
    result.meta = "@" & row[0]
    result.desc = "docs updated " & ago(row[3])
  of "Agents":
    # [name, tools written for, role, notes]
    let tools = if row.len > 1: row[1].splitWhitespace() else: @[]
    result.right = $tools.len & (if tools.len == 1: " tool" else: " tools")
    result.meta = if row.len > 2: dash(row[2]) else: "—"
    var written = "no coding tool installed here"
    if tools.len > 0:
      written = "written for " & tools.join(", ")
    if row.len > 3 and row[3] != "0":
      written.add("  ·  " & row[3] & " notes")
    result.desc = written
  of "Skills":
    # [name, linked, description]
    let linked = if row.len > 1: row[1] else: ""
    result.right = linked.split(' ')[0] & " agents"
    result.meta = if row.len > 2: dash(row[2]) else: "—"
    result.desc = if linked.contains(' ') and linked.split(' ', 1)[1].len >
        0: "linked: " & linked.split(' ', 1)[1]
                  else: "not linked"
  of "Rules":
    # [target, path]
    result.right = "rules"
    result.meta = if row.len > 1: dash(row[1]) else: "—"
    result.desc = "written by desk rules pull"
  of "Sync", "Rsync":
    result.right = if row.len > 4: dash(row[4]) else: "—"
    result.meta = if row.len > 2: dash(row[2]) else: "—"
    result.desc = if row.len > 3: dash(row[3]) else: "—"
  else:
    result.right = if row.len > 1: dash(row[1]) else: "—"
    result.meta = row.join(" · ")
    result.desc = ""

proc rowIcon(section: DashboardSection; row: seq[string]): (string, Color) =
  let p = tuiPalette()
  if section.title == "Tasks" and row.len > 3:
    case row[3]
    of "doing": return ("◐", p.warn)
    of "done": return ("●", p.ok)
    else: return ("○", p.tag)
  (sectionIcon(section.title), titleColor(section.title))

proc rightColor(section: DashboardSection; right: string): Color =
  let p = tuiPalette()
  if section.title == "Tasks":
    if right.startsWith("overdue") or right == "high": return p.bad
    if right.startsWith("due"): return p.warn
    if right == "done": return p.ok
    return p.muted
  p.tag

proc renderRow*(section: DashboardSection; row: seq[string]; width, index: int;
    selected: bool): string =
  let p = tuiPalette()
  let bg =
    if selected: p.rowBgSelected
    elif index mod 2 == 1: p.rowBgAlt
    else: p.rowBg
  let accent = titleColor(section.title)
  let marker = if selected: "▌ " else: "  "
  let bar = newStyle().background(bg).foreground(accent).render(marker)
  let inner = max(width - 2, 20)
  let parts = rowParts(section, row)
  let (icon, iconColor) = rowIcon(section, row)
  let done = section.title == "Tasks" and row.len > 3 and row[3] == "done"

  let iconCol = 2
  let rightCol = min(max(14, inner div 4), 28)
  let nameCol = max(8, inner - iconCol - rightCol)
  let line1 = bar &
      cell(bg, iconColor, iconCol, icon) &
      cell(bg, if done: p.muted elif selected: accent else: p.text, nameCol,
          parts.name, bold = not done) &
      cell(bg, rightColor(section, parts.right), rightCol, parts.right, right = true)

  let line2 = bar & cell(bg, p.muted, inner, parts.meta)
  let line3 = bar & cell(bg, extendedColor(240), inner, parts.desc, italic = true)
  line1 & "\n" & line2 & "\n" & line3

proc header*(data: DashboardData; width: int): string =
  let p = tuiPalette()
  let brand = newStyle().bold.foreground(p.primary).render("◆ desk")
  let where =
    if data.server.len == 0:
      newStyle().foreground(p.muted).render("  local only · desk init --git URL or desk server login URL")
    elif data.serverError.len > 0:
      newStyle().foreground(p.bad).render("  " & data.server & " is not answering")
    else:
      newStyle().foreground(p.ok).render("  ●") & newStyle().foreground(
          p.muted).render(" " & data.server)
  truncate(brand & where, width, "…")

proc tabBar*(data: DashboardData; state: ViewState; width: int): string =
  let p = tuiPalette()
  var parts: seq[string]
  for i, section in data.sections:
    let label = " " & $(i + 1) & " " & section.title & " " & $section.rows.len & " "
    if i == state.section:
      parts.add newStyle().bold.foreground(p.rowBg).background(
          titleColor(section.title)).render(label)
    else:
      parts.add newStyle().foreground(p.muted).background(p.rowBgAlt).render(label)
  truncate(parts.join(" "), width, "…")

proc statusLine*(state: ViewState; width: int): string =
  let p = tuiPalette()
  let filterText = if state.filter.len == 0: "" else: "filter /" &
      state.filter & "  ·  "
  let message = if state.message.len == 0: "ready" else: state.message
  let color = if message.startsWith("failed"): p.bad elif message.startsWith(
      "ok"): p.ok else: p.muted
  newStyle().foreground(p.muted).render(filterText) &
      newStyle().foreground(color).render(truncate(message, max(10, width -
          filterText.len), "…"))

proc keysFor*(title: string): string =
  ## The keys that do something on this tab, then the ones that always do.
  let own = case title
    of "Tasks": "a add · s start · x done · o reopen · d delete · enter show"
    of "Skills": "p pull · enter files · d delete on server"
    of "Agents": "p pull · enter files · d delete on server"
    of "Docs": "enter show · d delete on server"
    of "Projects": "a add · s where · d delete · enter details"
    of "Machines": "a add · s ssh · d delete · enter details"
    of "Templates": "a add · d delete · enter details"
    else: "enter details · d delete"
  own & " · / filter · : command · r reload · ←/→ tabs · ? help · q quit"

proc helpLine*(title: string; width: int): string =
  let p = tuiPalette()
  newStyle().foreground(p.muted).render(truncate(keysFor(title), width, "…"))

proc buildDecorContext*(m: DeskApp; dialogKind = "";
    dialogTitle = ""): DecorContext =
  let section = currentSection(m.data, m.state)
  let rows = sectionRows(m.data, m.state)
  let row = selectedRow(m.data, m.state)
  let parts = if row.len > 0: rowParts(section, row) else: ("", "", "", "")
  DecorContext(
    tab: section.title.toLowerAscii(),
    title: section.title,
    server: m.data.server,
    serverError: m.data.serverError,
    filter: m.state.filter,
    message: m.state.message,
    selectedName: parts.name,
    selectedMeta: parts.meta,
    selectedDesc: parts.desc,
    dialogKind: dialogKind,
    dialogTitle: dialogTitle,
    keys: keysFor(section.title),
    rowCount: rows.len,
    cursor: m.state.cursor,
  )

proc dashboardBody*(m: DeskApp): string =
  let p = tuiPalette()
  var state = m.state
  clampViewport(state, m.data, m.height)
  m.state = state

  let width = max(m.width - 4, 40)
  let contentHeight = max(m.height - 2, 10)
  let section = currentSection(m.data, state)
  let rows = sectionRows(m.data, state)
  let visibleRows = rowCapacity(m.height)
  let dctx = if decorEnabled(m.decor): buildDecorContext(m) else: DecorContext()

  var lines: seq[string]
  var headerLine = ""
  if decorEnabled(m.decor) and m.decor.config.header.len > 0:
    {.cast(gcsafe).}:
      let res = m.decor.renderZone(m.decor.config.header, width, dctx)
      if res.ok:
        headerLine = res.text
  if headerLine.len == 0:
    headerLine = header(m.data, width)
  lines.add headerLine
  lines.add tabBar(m.data, state, width)
  lines.add ""

  if rows.len == 0:
    var emptyText = ""
    if decorEnabled(m.decor) and m.decor.config.empty.len > 0:
      {.cast(gcsafe).}:
        let res = m.decor.renderZone(m.decor.config.empty, max(width - 6, 10), dctx)
        if res.ok:
          emptyText = res.text
    if emptyText.len == 0:
      emptyText = section.empty
    let empty = newStyle().foreground(p.muted).padding(1, 2).withBorder(
        roundedBorder()).render(emptyText)
    for line in empty.split('\n'):
      lines.add truncate(line, width, "…")
  else:
    let last = min(state.scroll + visibleRows, rows.len)
    for rowIndex in state.scroll ..< last:
      for line in renderRow(section, rows[rowIndex], width, rowIndex,
          rowIndex == state.cursor).split('\n'):
        lines.add line

  while lines.len < contentHeight - 2:
    lines.add ""
  lines.add statusLine(state, width)
  var footerLine = ""
  if decorEnabled(m.decor) and m.decor.config.footer.len > 0:
    {.cast(gcsafe).}:
      let res = m.decor.renderZone(m.decor.config.footer, width, dctx)
      if res.ok:
        footerLine = res.text
  if footerLine.len == 0:
    footerLine = helpLine(section.title, width)
  lines.add footerLine
  if lines.len > contentHeight:
    lines = lines[0 ..< contentHeight]
  lines.join("\n")

proc stripAnsi*(s: string): string =
  var i = 0
  while i < s.len:
    if s[i] == '\x1b':
      if i + 1 < s.len and s[i + 1] == '[':
        i += 2
        while i < s.len and (s[i] < '\x40' or s[i] > '\x7e'):
          inc i
        if i < s.len:
          inc i
      elif i + 1 < s.len and s[i + 1] == ']':
        i += 2
        while i < s.len and s[i] != '\x07':
          inc i
        if i < s.len:
          inc i
      else:
        i += 2
    else:
      result.add s[i]
      inc i

proc modal*(title: string; lines: seq[string]; scroll, width,
    height: int; decor: DecorClient = nil; dctx = DecorContext()): string =
  let p = tuiPalette()
  let modalWidth = max(36, min(width - 6, 96))
  let bodyRows = max(3, min(height - 10, 18))
  var titleBar = ""
  if decorEnabled(decor) and decor.config.dialog.len > 0:
    {.cast(gcsafe).}:
      let res = decor.renderZone(decor.config.dialog, max(8, modalWidth - 4),
          dctx, newStyle().background(p.panelBg))
      if res.ok:
        titleBar = res.text
  if titleBar.len == 0:
    titleBar = newStyle().bold.foreground(p.rowBg).background(
        p.primary).render(" " & title & " ")

  var body: seq[string]
  body.add titleBar
  body.add ""
  for i in 0 ..< bodyRows:
    let lineIndex = scroll + i
    let text = if lineIndex < lines.len: lines[lineIndex] else: ""
    body.add newStyle().foreground(p.text).render(truncate(text, max(8,
        modalWidth - 4), "…"))
  body.add ""
  if lines.len > bodyRows:
    body.add newStyle().foreground(p.muted).render(
        "↑/↓ scroll · pgup/pgdn jump · esc close")
  else:
    body.add newStyle().foreground(p.muted).render("enter/esc close")

  newStyle().padding(1, 2).foreground(p.primary).background(
      p.panelBg).withBorder(roundedBorder()).render(body.join("\n"))

proc promptModal*(title, value: string; width, height: int;
    decor: DecorClient = nil; dctx = DecorContext()): string =
  let p = tuiPalette()
  let modalWidth = max(36, min(width - 6, 96))
  var titleBar = ""
  if decorEnabled(decor) and decor.config.dialog.len > 0:
    {.cast(gcsafe).}:
      let res = decor.renderZone(decor.config.dialog, max(8, modalWidth - 4),
          dctx, newStyle().background(p.panelBg))
      if res.ok:
        titleBar = res.text
  if titleBar.len == 0:
    titleBar = newStyle().bold.foreground(p.rowBg).background(
        p.primary).render(" " & title & " ")
  let input = newStyle().foreground(p.text).background(p.rowBgSelected).width(
      max(12, modalWidth - 8)).render("› " & value & "▏")
  let body = titleBar & "\n\n" & input & "\n\n" &
      newStyle().foreground(p.muted).render(
      "enter accepts · esc cancels · backspace deletes")
  newStyle().padding(1, 2).foreground(p.primary).background(
      p.panelBg).withBorder(roundedBorder()).render(body)

proc overlay*(base, dialog: string; width, height: int): string =
  let w = max(width, 1)
  let h = max(height, 1)
  let dimmed = newStyle().foreground(extendedColor(238)).render(stripAnsi(base))
  var buf = newBuffer(w, h)
  newStyledString(dimmed).draw(buf)

  let dialogLines = dialog.split('\n')
  var dialogWidth = 0
  for line in dialogLines:
    dialogWidth = max(dialogWidth, stringWidth(line))
  var dialogBuf = newBuffer(max(dialogWidth, 1), max(dialogLines.len, 1))
  newStyledString(dialog).draw(dialogBuf)
  buf.blit(dialogBuf, max((w - dialogWidth) div 2, 0),
      max((h - dialogLines.len) div 2, 0))
  buf.render.replace("\r\n", "\n")

proc overlayScroll*(current, lineCount, delta: int): int =
  clampInt(current + delta, 0, max(0, lineCount - 1))

proc renderSnapshot*(data: DashboardData): string =
  result.add("desk tui\n")
  result.add("data: " & data.dataDir & "\n")
  result.add("server: " & (if data.server.len > 0: data.server else: "none") & "\n")
  for section in data.sections:
    result.add(section.title & ": " & $section.rows.len & "\n")

proc helpText*(): string =
  """
Navigation:
  ←/→ or h/l, Tab     switch tabs (or 1-9)
  ↑/↓ or j/k          move; PgUp/PgDn move faster

Everywhere:
  Enter   show details
  a       add (a form; on Tasks one line: "@project text +plan !high")
  d       delete the selected item, after confirming
  /       filter rows
  :       run any non-interactive desk command
  r       reload from disk and the desk server
  ?       this help
  q/Esc   quit

Tasks:
  s start · x done · o reopen

Agents, Skills, Rules:
  p pull / sync   ·   i (on Skills) install from git URL
"""
