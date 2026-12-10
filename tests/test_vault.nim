import std/[json, os, strutils]

import ../src/desk/agent_render
import test_support

compileBinary()

let scratch = "/tmp/desk-vault-test"
resetDir(scratch)

block agentRendererUnit:
  let manifest = """---
name: reviewer
description: Reviews code without editing
model: sonnet
skills: [diagram-design, doccleanup]
tools:
  allow: [read, grep, glob, bash(git diff *)]
  ask: [web.search]
  deny: [edit, write, bash(rm *)]
default: deny
---

Check for bugs and report file:line.
"""
  let rendered = renderAgentJson("reviewer", manifest)
  doAssert rendered["profile"]["name"].getStr() == "reviewer"
  doAssert rendered["profile"]["skills"].len == 2
  let claude = rendered["targets"]["claude"]["content"].getStr()
  doAssert "disallowedTools:" in claude and "Edit" in claude and
      "skills: [diagram-design, doccleanup]" in claude
  let oc = rendered["targets"]["opencode"]["content"].getStr()
  doAssert "edit: deny" in oc and "git diff *" in oc
  let codex = rendered["targets"]["codex"]["content"].getStr()
  doAssert "sandbox_mode = \"read-only\"" in codex
  let gemini = rendered["targets"]["gemini"]["content"].getStr()
  doAssert "read_file" in gemini
  let muse = rendered["targets"]["muse"]["path"].getStr()
  doAssert muse == ".config/muse/agents/reviewer.md"

# --- Full offline & git-synced vault end-to-end test ------------------------

let bareRemote = scratch / "vault-remote.git"
createDir(bareRemote)
discard checked("GIT_CONFIG_GLOBAL=/dev/null git -C " & quoteShell(bareRemote) & " init -q --bare")

let envA = freshEnv("vault-a")
let homeA = "/tmp/desk-vault-a-home"
createDir(homeA / ".claude")
createDir(homeA / ".codex")
createDir(homeA / ".agents")
let targetsA = homeA / ".claude/skills:" & homeA / ".codex/skills:" & homeA /
    ".agents/skills"
let wA = "DESK_SKILL_TARGETS=" & quoteShell(targetsA) & " " & desk(envA)

discard checked(wA & "init --git " & quoteShell("file://" & bareRemote))
discard checked(wA & "plan add v1 --project demo")
discard checked(wA & "todo add fix release +v1 !high --project demo")
let todosOut = checked(wA & "todo --project demo")
doAssert "fix release" in todosOut and "!high" in todosOut and "+v1" in todosOut
discard checked(wA & "todo start 1 --project demo")
discard checked(wA & "todo done 1 --project demo")
doAssert "nothing open; 1 done" in checked(wA & "todo --project demo")

let docSrc = scratch / "design.md"
writeFile(docSrc, "# Architecture\n\nEverything lives in git.\n")
discard checked(wA & "doc add " & quoteShell(docSrc) & " --project demo")
doAssert "Everything lives in git." in checked(wA & "doc show design.md --project demo")

discard checked(wA & "agent new reviewer Reviews diffs safely")
discard checked(wA & "agent pull")
doAssert fileExists(homeA / ".claude/agents/reviewer.md")
doAssert fileExists(homeA / ".codex/reviewer.config.toml")

# Install a skill from a local git repo, update upstream, and run `desk skill update`.
let skillOrigin = scratch / "skill-origin"
createDir(skillOrigin / "skills" / "sketch")
writeFile(skillOrigin / "skills" / "sketch" / "SKILL.md",
    "---\nname: sketch\ndescription: Sketch v1\n---\n# v1\n")
let qSkill = quoteShell(skillOrigin)
let gitInit = "GIT_CONFIG_GLOBAL=/dev/null git -C " & qSkill & " init -q" &
    " && git -C " & qSkill & " config user.email t@example.com" &
    " && git -C " & qSkill & " config user.name Tester" &
    " && git -C " & qSkill & " add -f ." &
    " && git -C " & qSkill & " commit -qm v1"
discard checked(gitInit)

discard checked(wA & "skill install " & quoteShell("file://" & skillOrigin) & " --all")
doAssert symlinkExists(homeA / ".agents/skills/sketch")
doAssert "Sketch v1" in readFile(homeA / ".agents/skills/sketch/SKILL.md")

writeFile(skillOrigin / "skills" / "sketch" / "SKILL.md",
    "---\nname: sketch\ndescription: Sketch v2\n---\n# v2\n")
let gitCommitV2 = "GIT_CONFIG_GLOBAL=/dev/null git -C " & qSkill &
    " add -f . && git -C " & qSkill & " commit -qm v2"
discard checked(gitCommitV2)
discard checked(wA & "skill update sketch")
doAssert "Sketch v2" in readFile(homeA / ".agents/skills/sketch/SKILL.md")

# Search works locally over the vault.
let searchOut = checked(wA & "search Architecture")
doAssert "design.md" in searchOut, searchOut

# Push machine A vault to bare remote, then clone onto machine B and verify everything arrives.
discard checked(wA & "sync")

let envB = freshEnv("vault-b")
let homeB = "/tmp/desk-vault-b-home"
createDir(homeB / ".claude")
let wB = "DESK_SKILL_TARGETS=" &
    quoteShell(homeB / ".claude/skills:" & homeB / ".agents/skills") &
    " " & desk(envB)

discard checked(wB & "init --git " & quoteShell("file://" & bareRemote))
discard checked(wB & "sync --pull")
doAssert "fix release" in checked(wB & "todo --done --project demo")
doAssert "Everything lives in git." in checked(wB & "doc show design.md --project demo")
doAssert symlinkExists(homeB / ".claude/skills/sketch")
doAssert "Sketch v2" in readFile(homeB / ".claude/skills/sketch/SKILL.md")
doAssert fileExists(homeB / ".claude/agents/reviewer.md")

echo "vault ok"
