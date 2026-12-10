import std/[os, strutils]

import test_support

compileBinary()

let envPrefix = freshEnv("env")
let desk = desk(envPrefix)
let proj = "/tmp/desk-env-proj"
resetDir(proj)
createDir(proj / "bin")
writeFile(proj / ".envrc", "export FOO=bar\nexport PATH=$PWD/bin:$PATH\n")

# Where the unload leg lands. Its own .envrc is left un-allowed on purpose: leaving a project
# must unload it either way, whether the new directory has no .envrc or one that is refused.
let outside = "/tmp/desk-env-outside"
resetDir(outside)
writeFile(outside / ".envrc", "export OUTSIDE=nope\n")

# --- allow gate -------------------------------------------------------------
# Before authorization, export must refuse and emit nothing.
let blocked = run("cd " & quoteShell(proj) & " && DESK_DIFF='' " & desk &
    "env export bash 2>/dev/null")
doAssert blocked.code != 0, "export should refuse un-allowed .envrc"
doAssert blocked.output.strip().len == 0, "refused export must emit nothing"

# Authorize.
discard checked(desk & "env allow " & quoteShell(proj))
let allowState = checked("cd " & quoteShell(proj) & " && " & desk & "env status")
doAssert allowState.contains("allowed:  yes")

# Deny revokes authorization.
discard checked(desk & "env deny " & quoteShell(proj))
let reblocked = run("cd " & quoteShell(proj) & " && DESK_DIFF='' " & desk &
    "env export bash 2>/dev/null")
doAssert reblocked.code != 0
discard checked(desk & "env allow " & quoteShell(proj))

# --- hook output ------------------------------------------------------------
let hookBash = checked(desk & "env hook bash")
doAssert hookBash.contains("__desk_env_hook")
doAssert hookBash.contains("PROMPT_COMMAND")
let hookFish = checked(desk & "env hook fish")
doAssert hookFish.contains("--on-variable PWD")

# --- core invariant: load across 3 cycles, PATH must not accumulate ---------
# Simulates a real shell: each cycle evals the emitted diff (which carries
# DESK_DIFF forward), then we count how many times the project bin appears.
let harness = """
set +e
cd '__PROJ__'
DESK_DIFF=''
eval "$(__DESK__ env export bash 2>/dev/null)"
eval "$(__DESK__ env export bash 2>/dev/null)"
eval "$(__DESK__ env export bash 2>/dev/null)"
BINS=$(echo "$PATH" | tr ':' '\n' | grep -c 'desk-env-proj/bin')
echo "CYCLES bins=$BINS foo=$FOO"
cd '__OUTSIDE__'
eval "$(__DESK__ env export bash 2>/dev/null)"
echo "UNLOAD foo=${FOO:-unset} outside=${OUTSIDE:-unset} bins=$(echo "$PATH" | tr ':' '\n' | grep -c 'desk-env-proj/bin')"
"""
let script = harness.replace("__PROJ__", proj).replace("__OUTSIDE__",
    outside).replace("__DESK__", quoteShell(Binary))
let cycleRes = run(envPrefix & "bash -c " & quoteShell(script))
doAssert cycleRes.code == 0, cycleRes.output
let accMsg = "PATH accumulated across cycles: " & cycleRes.output
doAssert cycleRes.output.contains("bins=1"), accMsg
doAssert cycleRes.output.contains("foo=bar"), cycleRes.output
let unloadMsg = "unload did not clear FOO: " & cycleRes.output
doAssert cycleRes.output.contains("UNLOAD foo=unset"), unloadMsg
let binsMsg = "unload left the project bin on PATH: " & cycleRes.output
doAssert cycleRes.output.contains("bins=0"), binsMsg
# The blocked .envrc must not have been applied while unloading the previous one.
let appliedMsg = "blocked .envrc was applied: " & cycleRes.output
doAssert cycleRes.output.contains("outside=unset"), appliedMsg

# --- json export parses -----------------------------------------------------
let jsonOut = run("cd " & quoteShell(proj) & " && DESK_DIFF='' " & desk &
    "env export json 2>/dev/null")
doAssert jsonOut.code == 0, jsonOut.output
doAssert jsonOut.output.contains("\"up\""), jsonOut.output
doAssert jsonOut.output.contains("\"down\""), jsonOut.output

# --- envrc in a parent dir resolves from a child ----------------------------
createDir(proj / "sub" / "deep")
let parentRes = run("cd " & quoteShell(proj / "sub" / "deep") &
    " && DESK_DIFF='' " & desk & "env export bash 2>/dev/null")
doAssert parentRes.code == 0, parentRes.output
let parentMsg = "envrc should resolve from child dir: " & parentRes.output
doAssert parentRes.output.contains("FOO"), parentMsg
