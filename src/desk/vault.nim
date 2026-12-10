## Pure Files + Git vault engine: works offline with zero server and syncs over git.

import std/[algorithm, base64, json, os, osproc, sha1, strutils, times, uri]

import ./agent_render
import ./config
import ./storage

type
  VaultError* = object of CatchableError

const
  GlobalRules* = "global"
  GlobalAbout* = "How agents work everywhere: say it once here."

proc vaultRoot*(): string =
  let fromEnv = getEnv("DESK_VAULT").strip()
  if fromEnv.len > 0:
    return expandTilde(fromEnv)
  let fromLua = appConfig().vault.strip()
  if fromLua.len > 0:
    return expandTilde(fromLua)
  dataRoot() / "vault"

proc vaultConfigured*(): bool =
  let root = vaultRoot()
  if getEnv("DESK_VAULT").strip().len > 0 or appConfig().vault.strip().len > 0:
    return dirExists(root)
  fileExists(root / "desk-vault.toml") or dirExists(root / ".git")

proc nowIso(): string =
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc validName(name: string): bool =
  if name.len == 0 or name.len > 100:
    return false
  for c in name:
    if c notin {'A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'}:
      return false
  true

proc cleanRelPath(path: string): string =
  var parts: seq[string]
  for seg in path.replace('\\', '/').split('/'):
    if seg.len == 0 or seg == ".":
      continue
    if seg == "..":
      raise newException(VaultError, "invalid relative path: " & path)
    parts.add(seg)
  if parts.len == 0:
    raise newException(VaultError, "empty relative path")
  parts.join("/")

proc runGit(dir: string; args: seq[string]): tuple[output: string;
    exitCode: int] =
  var cmd = "GIT_TERMINAL_PROMPT=0 git -C " & quoteShell(dir)
  for a in args:
    cmd.add(" " & quoteShell(a))
  execCmdEx(cmd)

proc vaultHasRemote*(): bool =
  let root = vaultRoot()
  if not dirExists(root / ".git"):
    return false
  let (_, code) = runGit(root, @["remote", "get-url", "origin"])
  code == 0

proc vaultRemoteUrl*(): string =
  let root = vaultRoot()
  if not dirExists(root / ".git"):
    return ""
  let (outText, code) = runGit(root, @["remote", "get-url", "origin"])
  if code == 0: outText.strip() else: ""

proc vaultCommit*(message: string) =
  let root = vaultRoot()
  if not dirExists(root / ".git"):
    return
  discard runGit(root, @["add", "-f", "-A"])
  let (st, _) = runGit(root, @["status", "--porcelain"])
  if st.strip().len == 0:
    return
  let (_, code) = runGit(root, @["commit", "-q", "-m", message])
  if code != 0:
    discard runGit(root, @["-c", "user.name=desk", "-c",
        "user.email=desk@local", "commit", "-q", "-m", message])

proc ensureVaultLayout(root: string) =
  for sub in ["projects", "skills", "agents", "rules", "templates", "machines", "rsync"]:
    createDir(root / sub)
  let marker = root / "desk-vault.toml"
  if not fileExists(marker):
    writeFile(marker, "schema_version = 2\n")

proc initVault*(gitUrl = ""; force = false): string =
  let root = vaultRoot()
  if gitUrl.len > 0:
    if dirExists(root) and not force:
      if dirExists(root / ".git"):
        let cur = vaultRemoteUrl()
        if cur == gitUrl:
          ensureVaultLayout(root)
          return root
        raise newException(VaultError,
            "vault already exists at " & root & " (pass --force to replace)")
    if force and dirExists(root):
      removeDir(root)
    createDir(parentDir(root))
    let qUrl = quoteShell(gitUrl)
    let qRoot = quoteShell(root)
    let (outText, code) = execCmdEx("GIT_TERMINAL_PROMPT=0 git clone --quiet " &
        qUrl & " " & qRoot)
    if code != 0:
      # Fallback for an empty or brand-new remote: init locally and attach origin.
      createDir(root)
      let (initOut, initCode) = runGit(root, @["init", "-q"])
      if initCode != 0:
        raise newException(VaultError, "git clone/init failed: " &
            outText.strip() & " " & initOut.strip())
      discard runGit(root, @["remote", "add", "origin", gitUrl])
    ensureVaultLayout(root)
    vaultCommit("chore:init desk vault")
    return root

  createDir(root)
  if not dirExists(root / ".git"):
    let (initOut, initCode) = runGit(root, @["init", "-q"])
    if initCode != 0:
      raise newException(VaultError, "git init failed: " & initOut.strip())
  ensureVaultLayout(root)
  vaultCommit("chore:init work vault")
  root

proc vaultSync*(pullOnly = false; pushOnly = false): tuple[pulled, pushed: bool;
    detail: string] =
  let root = vaultRoot()
  if not dirExists(root / ".git"):
    raise newException(VaultError, "vault is not a git repository: " & root)
  vaultCommit("chore:sync local changes")
  if not vaultHasRemote():
    return (false, false, "local vault (no git remote)")
  if not pushOnly:
    let (refsOut, refsCode) = runGit(root, @["ls-remote", "--heads", "origin"])
    if refsCode == 0 and refsOut.strip().len > 0:
      let (pullOut, pullCode) = runGit(root, @["pull", "--rebase",
          "--autostash", "--quiet"])
      if pullCode != 0:
        let noRef = "no tracking information" in pullOut or
            "couldn't find remote ref" in pullOut or
            "no such ref was fetched" in pullOut
        if not noRef:
          raise newException(VaultError, "git pull failed: " & pullOut.strip())
      else:
        result.pulled = true
  if not pullOnly:
    let (pushOut, pushCode) = runGit(root, @["push", "--quiet"])
    if pushCode != 0:
      let (upOut, upCode) = runGit(root, @["push", "-u", "origin", "HEAD", "--quiet"])
      if upCode != 0:
        raise newException(VaultError, "git push failed: " & upOut.strip() &
            " " & pushOut.strip())
    result.pushed = true
  result.detail = vaultRemoteUrl()

# --- Markdown frontmatter helpers for tasks & plans ---------------------------------------

proc parseMdFront(text: string): tuple[meta: JsonNode; body: string] =
  result.meta = newJObject()
  let (head, body, hasFront) = splitFrontmatter(text)
  result.body = body.strip(leading = false)
  if not hasFront:
    return
  for line in head.splitLines():
    let trimmed = line.strip()
    if trimmed.len == 0 or trimmed.startsWith("#"):
      continue
    let colon = trimmed.find(':')
    if colon <= 0:
      continue
    let key = trimmed[0 ..< colon].strip()
    var val = trimmed[colon + 1 .. ^1].strip()
    if val.len >= 2 and ((val[0] == '"' and val[^1] == '"') or
        (val[0] == '\'' and val[^1] == '\'')):
      val = val[1 ..< val.len - 1].replace("\\\"", "\"").replace("\\\\", "\\")
      result.meta[key] = %val
    elif val == "true":
      result.meta[key] = %true
    elif val == "false":
      result.meta[key] = %false
    else:
      try:
        result.meta[key] = %parseInt(val)
      except ValueError:
        result.meta[key] = %val

proc quoteFrontVal(s: string): string =
  "\"" & s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ") & "\""

proc formatTaskMd(t: JsonNode): string =
  var lines = @[
    "---",
    "number: " & $t["number"].getInt(),
    "title: " & quoteFrontVal(t["title"].getStr()),
    "state: " & t["state"].getStr("todo"),
    "priority: " & $t["priority"].getInt(1),
    "plan: " & $t{"plan_number"}.getInt(0),
    "due: " & quoteFrontVal(t{"due"}.getStr()),
    "issue: " & $t{"issue"}.getInt(0),
    "created: " & quoteFrontVal(t{"created"}.getStr()),
    "updated: " & quoteFrontVal(t{"updated"}.getStr()),
    "done_at: " & quoteFrontVal(t{"done_at"}.getStr()),
    "---",
  ]
  let notes = t{"notes"}.getStr().strip(leading = false)
  if notes.len > 0:
    lines.add("")
    lines.add(notes)
  lines.join("\n") & "\n"

proc formatPlanMd(l: JsonNode): string =
  var lines = @[
    "---",
    "number: " & $l["number"].getInt(),
    "title: " & quoteFrontVal(l["title"].getStr()),
    "state: " & l["state"].getStr("open"),
    "created: " & quoteFrontVal(l{"created"}.getStr()),
    "updated: " & quoteFrontVal(l{"updated"}.getStr()),
    "---",
  ]
  let notes = l{"notes"}.getStr().strip(leading = false)
  if notes.len > 0:
    lines.add("")
    lines.add(notes)
  lines.join("\n") & "\n"

# --- Projects -----------------------------------------------------------------------------

proc projectDir(name: string): string =
  vaultRoot() / "projects" / name

proc readProject(name: string): JsonNode =
  let pfile = projectDir(name) / "project.json"
  if not fileExists(pfile):
    return nil
  var p = parseFile(pfile)
  p["name"] = %name
  if not p.hasKey("namespace"): p["namespace"] = %""
  if not p.hasKey("description"): p["description"] = %""
  if not p.hasKey("language"): p["language"] = %""
  if not p.hasKey("tags"): p["tags"] = newJArray()
  if not p.hasKey("remotes"): p["remotes"] = newJArray()
  if not p.hasKey("agents"): p["agents"] = newJArray()
  var checkouts = newJObject()
  let coDir = projectDir(name) / "checkouts"
  if dirExists(coDir):
    for kind, path in walkDir(coDir):
      if kind == pcFile and path.endsWith(".json"):
        let machine = extractFilename(path)[0 ..< extractFilename(path).len - 5]
        try:
          checkouts[machine] = parseFile(path)
        except CatchableError:
          discard
  p["checkouts"] = checkouts
  p

proc listProjects(): JsonNode =
  result = newJArray()
  let pRoot = vaultRoot() / "projects"
  if not dirExists(pRoot):
    return
  var names: seq[string]
  for kind, path in walkDir(pRoot):
    if kind == pcDir and fileExists(path / "project.json"):
      names.add(extractFilename(path))
  names.sort()
  for name in names:
    let p = readProject(name)
    if p != nil:
      result.add(p)

proc saveProjectVault(data: JsonNode): JsonNode =
  let name = data{"name"}.getStr().strip()
  if not validName(name) or name == GlobalRules:
    raise newException(VaultError, "invalid project name: " & name)
  let old = readProject(name)
  let ts = nowIso()
  var p = if old != nil: copy(old) else: %*{
    "name": name, "namespace": "", "description": "", "language": "",
    "tags": [], "remotes": [], "agents": [], "created": ts, "updated": ts,
  }
  if p.hasKey("checkouts"):
    p.delete("checkouts")
  for field in ["namespace", "description", "language"]:
    if data.hasKey(field):
      p[field] = %data[field].getStr().strip()
  for arrField in ["tags", "remotes", "agents"]:
    if data.hasKey(arrField) and data[arrField].kind == JArray:
      p[arrField] = data[arrField]
  p["updated"] = %ts
  let pdir = projectDir(name)
  createDir(pdir)
  writeFile(pdir / "project.json", p.pretty() & "\n")
  if data.hasKey("checkout") and data["checkout"].kind == JObject:
    let co = data["checkout"]
    let machine = co{"machine"}.getStr().strip()
    if machine.len > 0 and validName(machine):
      createDir(pdir / "checkouts")
      let coJson = %*{"path": co{"path"}.getStr(), "seen": ts}
      writeFile(pdir / "checkouts" / (machine & ".json"), coJson.pretty() & "\n")
  vaultCommit("project(" & name & "):update")
  readProject(name)

proc deleteProjectVault(name: string) =
  let pdir = projectDir(name)
  if not dirExists(pdir):
    raise newException(VaultError, "no project named " & name)
  removeDir(pdir)
  vaultCommit("project(" & name & "):delete")

# --- Plans & Tasks ------------------------------------------------------------------------

proc readPlans(pname: string): seq[JsonNode] =
  let dir = projectDir(pname) / "plans"
  if not dirExists(dir):
    return
  var files: seq[string]
  for kind, path in walkDir(dir):
    if kind == pcFile and path.endsWith(".md"):
      files.add(path)
  files.sort()
  for path in files:
    let (meta, body) = parseMdFront(readFile(path))
    let num = meta{"number"}.getInt(0)
    if num <= 0:
      continue
    result.add(%*{
      "number": num,
      "project_name": pname,
      "title": meta{"title"}.getStr(),
      "state": meta{"state"}.getStr("open"),
      "notes": body,
      "created": meta{"created"}.getStr(),
      "updated": meta{"updated"}.getStr(),
    })
  result.sort(proc (a, b: JsonNode): int = cmp(a["number"].getInt(), b[
      "number"].getInt()))

proc readTasks(pname: string; stateFilter = ""; planFilter = ""): seq[JsonNode] =
  let dir = projectDir(pname) / "tasks"
  if not dirExists(dir):
    return
  let plans = readPlans(pname)
  var files: seq[string]
  for kind, path in walkDir(dir):
    if kind == pcFile and path.endsWith(".md"):
      files.add(path)
  files.sort()
  for path in files:
    let (meta, body) = parseMdFront(readFile(path))
    let num = meta{"number"}.getInt(0)
    if num <= 0:
      continue
    let st = meta{"state"}.getStr("todo")
    if stateFilter.len > 0 and st != stateFilter:
      continue
    let planNum = meta{"plan"}.getInt(0)
    var planTitle = ""
    for l in plans:
      if l["number"].getInt() == planNum:
        planTitle = l["title"].getStr()
        break
    if planFilter.len > 0 and $planNum != planFilter and
        planTitle.toLowerAscii() != planFilter.toLowerAscii():
      continue
    result.add(%*{
      "number": num,
      "project_name": pname,
      "title": meta{"title"}.getStr(),
      "state": st,
      "priority": meta{"priority"}.getInt(1),
      "plan_number": planNum,
      "plan_title": planTitle,
      "due": meta{"due"}.getStr(),
      "issue": meta{"issue"}.getInt(0),
      "notes": body,
      "created": meta{"created"}.getStr(),
      "updated": meta{"updated"}.getStr(),
      "done_at": meta{"done_at"}.getStr(),
    })
  result.sort(proc (a, b: JsonNode): int = cmp(a["number"].getInt(), b[
      "number"].getInt()))

proc findPlanNumber(pname: string; token: string): int =
  let clean = token.strip()
  if clean.len == 0 or clean == "none":
    return 0
  try:
    let n = parseInt(clean)
    for l in readPlans(pname):
      if l["number"].getInt() == n:
        return n
  except ValueError:
    discard
  for l in readPlans(pname):
    if l["title"].getStr().toLowerAscii() == clean.toLowerAscii():
      return l["number"].getInt()
  0

proc applyQuickText(pname, text: string; data: JsonNode): JsonNode =
  result = if data != nil: copy(data) else: newJObject()
  var words: seq[string]
  for w in text.splitWhitespace():
    if w == "!high" or w == "!!":
      result["priority"] = %2
    elif w == "!low":
      result["priority"] = %0
    elif w.startsWith("+") and w.len > 1:
      result["plan"] = %w[1 .. ^1]
    else:
      words.add(w)
  result["title"] = %words.join(" ")

proc saveTaskVault(pname: string; dataIn: JsonNode; num = 0): JsonNode =
  if readProject(pname) == nil:
    discard saveProjectVault(%*{"name": pname})
  let data =
    if dataIn != nil and dataIn.hasKey("quick"):
      applyQuickText(pname, dataIn["quick"].getStr(), dataIn)
    else:
      dataIn
  let dir = projectDir(pname) / "tasks"
  createDir(dir)
  var targetNum = num
  var old: JsonNode = nil
  if targetNum > 0:
    for t in readTasks(pname):
      if t["number"].getInt() == targetNum:
        old = t
        break
    if old == nil:
      raise newException(VaultError, "no such task #" & $targetNum)
  else:
    var maxNum = 0
    for t in readTasks(pname):
      maxNum = max(maxNum, t["number"].getInt())
    targetNum = maxNum + 1

  let ts = nowIso()
  var t = if old != nil: copy(old) else: %*{
    "number": targetNum, "project_name": pname, "title": "", "state": "todo",
    "priority": 1, "plan_number": 0, "plan_title": "", "due": "", "issue": 0,
    "notes": "", "created": ts, "updated": ts, "done_at": "",
  }
  if data != nil:
    if data.hasKey("title"): t["title"] = %data["title"].getStr().strip()
    if data.hasKey("notes"): t["notes"] = %data["notes"].getStr()
    if data.hasKey("state"):
      let st = data["state"].getStr()
      if st in ["todo", "doing", "done"]:
        t["state"] = %st
        if st == "done" and t["done_at"].getStr().len == 0:
          t["done_at"] = %ts
        elif st != "done":
          t["done_at"] = %""
    if data.hasKey("priority"): t["priority"] = %data["priority"].getInt(1)
    if data.hasKey("due"): t["due"] = %data["due"].getStr().strip()
    if data.hasKey("issue"):
      let issueVal =
        if data["issue"].kind == JInt: data["issue"].getInt(0)
        else:
          try: parseInt(data["issue"].getStr().strip())
          except ValueError: 0
      t["issue"] = %issueVal
    if data.hasKey("plan"):
      let pn =
        if data["plan"].kind == JInt: data["plan"].getInt()
        elif data["plan"].kind == JNull: 0
        else: findPlanNumber(pname, data["plan"].getStr())
      t["plan_number"] = %pn
  if t["title"].getStr().len == 0:
    raise newException(VaultError, "task title is required")
  t["updated"] = %ts
  writeFile(dir / ($targetNum & ".md"), formatTaskMd(t))
  vaultCommit("todo(" & pname & "):#" & $targetNum)
  for refreshed in readTasks(pname):
    if refreshed["number"].getInt() == targetNum:
      return refreshed
  t

proc planWithCounts(pname: string; plan: JsonNode;
    includeTasks = false): JsonNode =
  result = copy(plan)
  let ptasks = readTasks(pname, planFilter = $plan["number"].getInt())
  var done = 0
  for t in ptasks:
    if t["state"].getStr() == "done": inc done
  result["total"] = %ptasks.len
  result["done"] = %done
  if includeTasks:
    result["tasks"] = newJArray()
    for t in ptasks:
      result["tasks"].add(t)

proc savePlanVault(pname: string; data: JsonNode; num = 0): JsonNode =
  if readProject(pname) == nil:
    discard saveProjectVault(%*{"name": pname})
  let dir = projectDir(pname) / "plans"
  createDir(dir)
  var targetNum = num
  var old: JsonNode = nil
  if targetNum > 0:
    for l in readPlans(pname):
      if l["number"].getInt() == targetNum:
        old = l
        break
    if old == nil:
      raise newException(VaultError, "no such plan #" & $targetNum)
  else:
    var maxNum = 0
    for l in readPlans(pname):
      maxNum = max(maxNum, l["number"].getInt())
    targetNum = maxNum + 1
  let ts = nowIso()
  var l = if old != nil: copy(old) else: %*{
    "number": targetNum, "project_name": pname, "title": "", "state": "open",
    "notes": "", "created": ts, "updated": ts,
  }
  if data != nil:
    if data.hasKey("title"): l["title"] = %data["title"].getStr().strip()
    if data.hasKey("notes"): l["notes"] = %data["notes"].getStr()
    if data.hasKey("state") and data["state"].getStr() in ["open", "closed"]:
      l["state"] = %data["state"].getStr()
  if l["title"].getStr().len == 0:
    raise newException(VaultError, "plan title is required")
  l["updated"] = %ts
  writeFile(dir / ($targetNum & ".md"), formatPlanMd(l))
  vaultCommit("plan(" & pname & "):#" & $targetNum)
  planWithCounts(pname, l)

# --- Bundles (skills, agents, rules, templates, docs) -------------------------------------

proc bundleDir(plural, name: string): string =
  case plural
  of "templates", "skills", "agents":
    vaultRoot() / plural / name
  of "docs":
    projectDir(name) / "docs"
  of "rules":
    if name == GlobalRules: vaultRoot() / "rules" / GlobalRules
    else: projectDir(name) / "rules"
  else:
    raise newException(VaultError, "unknown bundle kind: " & plural)

proc bundleManifest(plural: string): string =
  case plural
  of "templates": "template.lua"
  of "skills": "SKILL.md"
  of "agents": "AGENT.md"
  of "docs": "README.md"
  of "rules": "AGENTS.md"
  else: ""

proc extractFrontDesc(text: string): string =
  let (head, _, hasFront) = splitFrontmatter(text)
  if not hasFront:
    return ""
  let lines = head.splitLines()
  for i, line in lines:
    if line.startsWith("description:"):
      var val = line["description:".len .. ^1].strip()
      if val in ["", ">", "|", ">-", "|-"]:
        var parts: seq[string]
        for j in i + 1 ..< lines.len:
          if lines[j].strip().len > 0 and not lines[j].startsWith(" ") and
              not lines[j].startsWith("\t"):
            break
          if lines[j].strip().len > 0:
            parts.add(lines[j].strip())
        val = parts.join(" ")
      return val.strip(chars = {'\'', '"'})
  ""

proc describeBundle(plural, dir: string): string =
  let manifest = dir / bundleManifest(plural)
  if not fileExists(manifest):
    return ""
  let text = readFile(manifest)
  if plural in ["skills", "agents"]:
    return extractFrontDesc(text)
  if plural in ["docs", "rules"]:
    for line in text.splitLines():
      let s = line.strip()
      if s.len > 0 and not s.startsWith("#") and not s.startsWith("<") and
          not s.startsWith("!") and not s.startsWith("---"):
        return s[0 ..< min(s.len, 200)]
    return ""
  # template.lua: description = "..."
  for line in text.splitLines():
    let idx = line.find("description")
    if idx >= 0:
      let q1 = line.find('"', idx)
      if q1 >= 0:
        let q2 = line.find('"', q1 + 1)
        if q2 > q1:
          return line[q1 + 1 ..< q2]
  ""

proc bundleFilesJson(dir: string; withData: bool): tuple[files: JsonNode;
    hash: string; updated: string] =
  result.files = newJArray()
  var rels: seq[string]
  if dirExists(dir):
    for rel in walkDirRec(dir, relative = true, skipSpecial = true):
      let full = dir / rel
      if symlinkExists(full):
        continue
      let parts = rel.replace('\\', '/').split('/')
      if ".git" in parts:
        continue
      rels.add(parts.join("/"))
  rels.sort()
  var hashInput = ""
  var latest = 0'i64
  for rel in rels:
    let full = dir / rel
    let raw = readFile(full)
    let mode = if fpUserExec in getFilePermissions(full): 0o755 else: 0o644
    let mtime = getLastModificationTime(full).toUnix()
    if mtime > latest:
      latest = mtime
    hashInput.add(rel & "\0" & $mode & "\0" & $secureHash(raw) & "\n")
    var entry = %*{"path": rel, "mode": mode, "size": raw.len}
    if withData:
      entry["data"] = %base64.encode(raw)
    result.files.add(entry)
  result.hash = ($secureHash(hashInput)).toLowerAscii()
  result.updated =
    if latest > 0: fromUnix(latest).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    else: nowIso()

proc listVaultBundles*(plural: string): JsonNode =
  result = newJArray()
  var names: seq[string]
  case plural
  of "templates", "skills", "agents":
    let root = vaultRoot() / plural
    if dirExists(root):
      for kind, path in walkDir(root):
        if kind == pcDir and not extractFilename(path).startsWith("."):
          names.add(extractFilename(path))
  of "docs":
    let pRoot = vaultRoot() / "projects"
    if dirExists(pRoot):
      for kind, path in walkDir(pRoot):
        if kind == pcDir and dirExists(path / "docs"):
          names.add(extractFilename(path))
  of "rules":
    if dirExists(vaultRoot() / "rules" / GlobalRules):
      names.add(GlobalRules)
    let pRoot = vaultRoot() / "projects"
    if dirExists(pRoot):
      for kind, path in walkDir(pRoot):
        if kind == pcDir and dirExists(path / "rules"):
          names.add(extractFilename(path))
  else: discard
  names.sort()
  for name in names:
    let dir = bundleDir(plural, name)
    let info = bundleFilesJson(dir, withData = false)
    result.add(%*{
      "name": name,
      "description": describeBundle(plural, dir),
      "updated": info.updated,
      "hash": info.hash,
      "files": info.files.len,
    })

proc getVaultBundle*(plural, name: string; withData = true): JsonNode =
  let dir = bundleDir(plural, name)
  if plural == "rules" and name == GlobalRules and not dirExists(dir):
    createDir(dir)
    writeFile(dir / "AGENTS.md", "# Rules\n\n" & GlobalAbout & "\n")
  elif plural in ["docs", "rules"] and not dirExists(dir) and readProject(
      name) != nil:
    createDir(dir)
    if plural == "rules":
      writeFile(dir / "AGENTS.md", "# Rules\n\nHow agents work in " & name & ".\n")
  if not dirExists(dir):
    raise newException(VaultError, "no " & plural & " named " & name)
  let info = bundleFilesJson(dir, withData)
  %*{
    "name": name,
    "description": describeBundle(plural, dir),
    "updated": info.updated,
    "hash": info.hash,
    "files": info.files,
  }

proc putVaultBundle*(plural, name: string; files: JsonNode): JsonNode =
  if not validName(name):
    raise newException(VaultError, "invalid name: " & name)
  let dir = bundleDir(plural, name)
  removeDir(dir)
  createDir(dir)
  for f in files:
    let rel = cleanRelPath(f["path"].getStr())
    let target = dir / rel
    createDir(parentDir(target))
    writeFile(target, base64.decode(f["data"].getStr()))
    let mode = f{"mode"}.getInt(0o644)
    var perms = {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead}
    if (mode and 0o111) != 0:
      perms.incl({fpUserExec, fpGroupExec, fpOthersExec})
    setFilePermissions(target, perms)
  vaultCommit(plural & "(" & name & "):update")
  let info = bundleFilesJson(dir, withData = false)
  %*{
    "name": name,
    "description": describeBundle(plural, dir),
    "updated": info.updated,
    "hash": info.hash,
  }

proc deleteVaultBundle*(plural, name: string) =
  let dir = bundleDir(plural, name)
  if not dirExists(dir):
    raise newException(VaultError, "no " & plural & " named " & name)
  removeDir(dir)
  vaultCommit(plural & "(" & name & "):delete")

proc renderVaultRules(name: string): JsonNode =
  let isProj = name != GlobalRules
  let p = if isProj: readProject(name) else: nil
  if isProj and p == nil:
    raise newException(VaultError, "no project named " & name)
  let dir = bundleDir("rules", name)
  let manifest = dir / "AGENTS.md"
  let about = if isProj: "How agents work in " & name & "." else: GlobalAbout
  let starter = "# Rules\n\n" & about
  var text = if fileExists(manifest): readFile(manifest).strip(
      leading = false) else: "# " & name
  let edited = fileExists(manifest) and text != starter
  var hasAgents = false
  if p != nil and p["agents"].len > 0:
    hasAgents = true
    var lines = @["", "", "## Agents for this project", ""]
    for a in p["agents"]:
      let aname = a.getStr()
      let apath = bundleDir("agents", aname) / "AGENT.md"
      let role = if fileExists(apath): parseAgentProfile(readFile(apath),
          aname).description else: ""
      lines.add("- **" & aname & "**" & (if role.len > 0: ": " & role else: ""))
    text.add(lines.join("\n"))
  %*{"name": name, "content": text & "\n", "project": isProj,
     "write": edited or hasAgents}

proc searchVault(q: string; limit = 40): JsonNode =
  result = %*{"projects": [], "tasks": [], "plans": [], "files": []}
  let needle = q.strip().toLowerAscii()
  if needle.len < 2:
    return
  for p in listProjects():
    let pname = p["name"].getStr()
    let desc = p["description"].getStr()
    if needle in pname.toLowerAscii() or needle in desc.toLowerAscii():
      if result["projects"].len < limit:
        result["projects"].add(%*{"name": pname, "namespace": p[
            "namespace"].getStr(), "description": desc})
    for t in readTasks(pname):
      if needle in t["title"].getStr().toLowerAscii() or
          needle in t["notes"].getStr().toLowerAscii():
        if result["tasks"].len < limit:
          result["tasks"].add(%*{"number": t["number"].getInt(),
              "title": t["title"].getStr(), "state": t["state"].getStr(),
              "project": pname})
    for l in readPlans(pname):
      if needle in l["title"].getStr().toLowerAscii() or
          needle in l["notes"].getStr().toLowerAscii():
        if result["plans"].len < limit:
          result["plans"].add(%*{"number": l["number"].getInt(),
              "title": l["title"].getStr(), "state": l["state"].getStr(),
              "project": pname})

  for (plural, singular) in [("docs", "doc"), ("rules", "rule"),
      ("agents", "agent"), ("skills", "skill"), ("templates", "template")]:
    for b in listVaultBundles(plural):
      let bname = b["name"].getStr()
      let dir = bundleDir(plural, bname)
      let info = bundleFilesJson(dir, withData = false)
      for f in info.files:
        if result["files"].len >= limit:
          break
        let rel = f["path"].getStr()
        let full = dir / rel
        var snippet = ""
        var hit = needle in rel.toLowerAscii()
        if not hit and f["size"].getInt() < 512_000:
          let text = readFile(full)
          if '\0' notin text:
            let idx = text.toLowerAscii().find(needle)
            if idx >= 0:
              hit = true
              let startIdx = max(0, idx - 30)
              let endIdx = min(text.len, idx + needle.len + 70)
              snippet = text[startIdx ..< endIdx].replace('\n', ' ').strip()
        if hit:
          result["files"].add(%*{"kind": singular, "name": bname, "path": rel,
              "snippet": snippet})

# --- Unified API router for local/git vault -----------------------------------------------

proc parseQuery(qs: string): seq[(string, string)] =
  for pair in qs.split('&'):
    if pair.len == 0:
      continue
    let eq = pair.find('=')
    if eq >= 0:
      result.add((decodeUrl(pair[0 ..< eq]), decodeUrl(pair[eq + 1 .. ^1])))
    else:
      result.add((decodeUrl(pair), ""))

proc qval(params: seq[(string, string)]; key: string): string =
  for (k, v) in params:
    if k == key:
      return v
  ""

proc vaultApi*(pathWithQuery: string; meth = "GET";
    body: JsonNode = nil): JsonNode =
  let qpos = pathWithQuery.find('?')
  let rawPath = if qpos >= 0: pathWithQuery[0 ..< qpos] else: pathWithQuery
  let params = if qpos >= 0: parseQuery(pathWithQuery[qpos + 1 .. ^1]) else: @[]
  var parts: seq[string]
  for seg in rawPath.split('/'):
    if seg.len > 0:
      parts.add(decodeUrl(seg))

  if parts == @["search"] and meth == "GET":
    return searchVault(qval(params, "q"))

  if parts == @["tasks"] and meth == "GET":
    let state = qval(params, "state")
    var outArr = newJArray()
    for p in listProjects():
      for t in readTasks(p["name"].getStr(), state):
        outArr.add(t)
    return outArr

  if parts.len >= 1 and parts[0] in ["templates", "skills", "agents", "docs", "rules"]:
    let plural = parts[0]
    if parts.len == 1 and meth == "GET":
      return listVaultBundles(plural)
    if parts.len == 2:
      if meth == "GET":
        return getVaultBundle(plural, parts[1], withData = qval(params,
            "meta").len == 0)
      if meth == "PUT":
        if body == nil or not body.hasKey("files"):
          raise newException(VaultError, "missing files list")
        return putVaultBundle(plural, parts[1], body["files"])
      if meth == "DELETE":
        deleteVaultBundle(plural, parts[1])
        return %*{"deleted": parts[1]}
    if parts.len == 3 and parts[2] == "render" and meth == "GET":
      if plural == "agents":
        let manifest = bundleDir("agents", parts[1]) / "AGENT.md"
        if not fileExists(manifest):
          raise newException(VaultError, "no agent named " & parts[1])
        return renderAgentJson(parts[1], readFile(manifest))
      if plural == "rules":
        return renderVaultRules(parts[1])

  if parts == @["projects"]:
    if meth == "GET":
      return listProjects()
    if meth == "POST":
      return saveProjectVault(body)

  if parts.len >= 2 and parts[0] == "projects":
    let pname = parts[1]
    let rest = if parts.len > 2: parts[2 .. ^1] else: @[]
    if rest.len == 0:
      if meth in ["PATCH", "PUT"]:
        var merged = if body != nil: copy(body) else: newJObject()
        merged["name"] = %pname
        return saveProjectVault(merged)
      if meth == "DELETE":
        deleteProjectVault(pname)
        return %*{"deleted": pname}
      let p = readProject(pname)
      if p == nil:
        raise newException(VaultError, "no project named " & pname)
      var res = copy(p)
      res["tasks"] = newJArray()
      for t in readTasks(pname): res["tasks"].add(t)
      res["plans"] = newJArray()
      for l in readPlans(pname): res["plans"].add(l)
      return res
    if rest == @["tasks"]:
      if meth == "GET":
        var arr = newJArray()
        for t in readTasks(pname, qval(params, "state"), qval(params, "plan")):
          arr.add(t)
        return arr
      if meth == "POST":
        return saveTaskVault(pname, body)
    if rest.len == 2 and rest[0] == "tasks":
      let num =
        try: parseInt(rest[1])
        except ValueError: raise newException(VaultError,
            "invalid task number: " & rest[1])
      if meth == "GET":
        for t in readTasks(pname):
          if t["number"].getInt() == num:
            return t
        raise newException(VaultError, "no such task #" & $num)
      if meth in ["PATCH", "PUT"]:
        return saveTaskVault(pname, body, num)
      if meth == "DELETE":
        let tfile = projectDir(pname) / "tasks" / ($num & ".md")
        if not fileExists(tfile):
          raise newException(VaultError, "no such task #" & $num)
        removeFile(tfile)
        vaultCommit("todo(" & pname & "):delete #" & $num)
        return %*{"deleted": num}
    if rest == @["plans"]:
      if meth == "GET":
        var arr = newJArray()
        for l in readPlans(pname):
          arr.add(planWithCounts(pname, l))
        return arr
      if meth == "POST":
        return savePlanVault(pname, body)
    if rest.len == 2 and rest[0] == "plans":
      let num =
        try: parseInt(rest[1])
        except ValueError: raise newException(VaultError,
            "invalid plan number: " & rest[1])
      if meth == "GET":
        for l in readPlans(pname):
          if l["number"].getInt() == num:
            return planWithCounts(pname, l, includeTasks = true)
        raise newException(VaultError, "no such plan #" & $num)
      if meth in ["PATCH", "PUT"]:
        return savePlanVault(pname, body, num)
      if meth == "DELETE":
        let pfile = projectDir(pname) / "plans" / ($num & ".md")
        if not fileExists(pfile):
          raise newException(VaultError, "no such plan #" & $num)
        removeFile(pfile)
        vaultCommit("plan(" & pname & "):delete #" & $num)
        return %*{"deleted": num}

  raise newException(VaultError, "unsupported vault route: " & meth & " " & rawPath)
