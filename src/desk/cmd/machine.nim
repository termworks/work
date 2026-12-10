## `desk machine` — SSH host registry, config emission, and health checks.

import std/[os, osproc, sequtils, strutils]

import ../cliargs
import ../config
import ../jsonfmt
import ./machine_remote
import ./tunnel
import ../ssh
import ../machines/facts
import ../projects/locate
import ../store/machines
import ../store/projects
import ../types
import ../util

proc showMachineHelp() =
  echo """
Usage: desk machine <COMMAND>

Commands:
  add NAME IP[:PORT][:IFACE]... [--username USER] [--key KEY] [-J PROXY] [-A] [--tag TAG]
  list [--raw] [--json]
  info NAME
  set NAME [--username USER] [--key KEY] [-J PROXY] [-A|--no-forward-agent]
  rename OLD NEW
  host add NAME IP[:PORT][:IFACE]...
  host remove NAME IFACE
  run NAME -- COMMAND | run --all|--tag TAG -- COMMAND
  facts NAME | facts --all|--tag TAG [--refresh]
  push SOURCE... NAME:DEST [--all] [--tag TAG] [--dry-run]
  pull NAME:SOURCE DEST [--dry-run]
  tag NAME TAG...  |  untag NAME TAG...
  tunnel add|list|start|stop|remove …
  ssh-config [NAME] [--write]
  check NAME [--ssh] [--timeout MS]
  check --all [--ssh] [--timeout MS]
  pick
  connect NAME [--interface IFACE] [--command COMMAND] [--dry-run]
  remove NAME

Selecting machines:
  --all                     every registered machine
  --tag TAG                 every machine carrying that tag (repeatable)

SSH options:
  -J, --proxy-jump PROXY    ssh ProxyJump host
  -A, --forward-agent       enable SSH agent forwarding
  --ssh (check)             test real SSH auth instead of TCP reachability

All ssh invocations reuse a ControlMaster socket (under the desk data dir)
so connect/check/sync share one connection per machine+interface.
"""

proc handleMachine*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or args[0] in ["-h", "--help"]:
    showMachineHelp()
    return
  let command = args[0]
  args.delete(0)
  if command notin ["tunnel", "tunnels"] and popFlag(args, ["-h", "--help"]):
    showMachineHelp()
    return
  let path = ensureMachinesFile()
  var machines = parseMachines(path)

  case command
  of "add", "a", "new":
    let cfg = appConfig()
    let defaultUser = if cfg.sshUsername.len > 0: cfg.sshUsername else: getEnv(
        "USER", "root")
    let defaultKey = if cfg.sshKey.len > 0: cfg.sshKey else: getHomeDir() /
        ".ssh" / "id_rsa"
    let username = popValue(args, ["-u", "--username"], defaultUser)
    let key = popValue(args, ["-k", "--key"], defaultKey)
    let proxyJump = popValue(args, ["-J", "--proxy-jump"])
    let forwardAgent = popFlag(args, ["-A", "--forward-agent"])
    let tags = popValues(args, ["--tag", "--tags"])
    rejectUnknownOptions(args)
    requireArgs(args, 2, "desk machine add NAME IP[:PORT][:IFACE]... [options]")
    let name = args[0]
    args.delete(0)
    let hosts = args.mapIt(parseHost(it))
    var idx = -1
    for i, machine in machines:
      if machine.name == name:
        idx = i
        break
    if idx >= 0:
      for host in hosts:
        if machines[idx].hosts.anyIt(it.iface == host.iface):
          die("Error: Machine with name " & name & " and interface " &
              host.iface & " already exists")
      machines[idx].hosts.add(hosts)
      machines[idx].username = username
      machines[idx].key = key
      machines[idx].proxyJump = proxyJump
      machines[idx].forwardAgent = forwardAgent
      for tag in tags:
        if tag notin machines[idx].tags:
          machines[idx].tags.add(tag)
    else:
      machines.add(Machine(name: name, username: username, key: key,
          proxyJump: proxyJump, forwardAgent: forwardAgent, tags: tags,
          hosts: hosts))
    writeMachines(path, machines)
    echo "Machine '" & name & "' added successfully"
  of "list", "l", "ls":
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    discard popFlag(args, ["-H", "--hosty"])
    rejectUnknownOptions(args)
    let allMachines = mergeMachines(machines)
    if asJson:
      printJsonArray(allMachines, machineJson)
    elif raw:
      for machine in allMachines:
        for host in machine.hosts:
          echo machine.name & "\t" & machine.username & "\t" & host.ip & "\t" &
              host.port & "\t" & host.iface
    else:
      # How many projects are on each machine, and what it is. Both are things you look up about a
      # machine, so they live where the machines are listed rather than in a command of their own.
      let projects = mergeProjects(parseProjects(ensureProjectsFile()))
      let known = parseFacts(factsFile())
      var rows: seq[seq[string]]
      for machine in allMachines:
        var count = 0
        for project in projects:
          if machineLabel(project) == machine.name:
            count.inc
        let idx = findFacts(known, machine.name)
        rows.add(@[
          machine.name,
          machine.username,
          machine.hosts.mapIt(it.ip & ":" & it.port & ":" & it.iface).join(
              ", "),
          noneIfEmpty(machine.tags.join(", ")),
          $count,
          if idx >= 0: unknownIfEmpty(known[idx].os) else: "unknown"
        ])
      # This machine holds projects too, and it is not in the registry -- leaving it out would make
      # a listing that answers "where is everything" with everything except here.
      var localCount = 0
      for project in projects:
        if project.machine.len == 0:
          localCount.inc
      if localCount > 0:
        rows.add(@["local", "-", "-", "None", $localCount, "this machine"])
      echo table(@["Name", "Username", "Addresses", "Tags", "Projects", "OS"], rows)
  of "info", "i", "show":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "desk machine info NAME")
    let name = args[0]
    for machine in mergeMachines(machines):
      if machine.name == name:
        echo "Machine: " & machine.name
        echo "Username: " & machine.username
        echo "Key: " & noneIfEmpty(machine.key)
        echo "ProxyJump: " & noneIfEmpty(machine.proxyJump)
        echo "ForwardAgent: " & (if machine.forwardAgent: "yes" else: "no")
        echo "Tags: " & (if machine.tags.len ==
            0: "None" else: machine.tags.join(", "))
        echo "Hosts:"
        if machine.hosts.len == 0:
          echo "  None"
        else:
          for host in machine.hosts:
            echo "  " & host.ip & ":" & host.port & " (" & host.iface & ")"
        return
    die("Machine '" & name & "' not found")
  of "set", "update", "edit":
    let username = popValue(args, ["-u", "--username"])
    let key = popValue(args, ["-k", "--key"])
    let proxyJump = popValue(args, ["-J", "--proxy-jump"])
    let forwardAgent = popFlag(args, ["-A", "--forward-agent"])
    let noForwardAgent = popFlag(args, ["--no-forward-agent"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "desk machine set NAME [options]")
    if username.len == 0 and key.len == 0 and proxyJump.len == 0 and
        not forwardAgent and not noForwardAgent:
      die("No machine fields were provided", 2)
    let name = args[0]
    for i in 0 .. machines.high:
      if machines[i].name == name:
        if username.len > 0:
          machines[i].username = username
        if key.len > 0:
          machines[i].key = key
        if proxyJump.len > 0:
          machines[i].proxyJump = proxyJump
        if forwardAgent:
          machines[i].forwardAgent = true
        if noForwardAgent:
          machines[i].forwardAgent = false
        writeMachines(path, machines)
        echo "Machine '" & name & "' updated successfully"
        return
    die("Machine '" & name & "' not found")
  of "rename", "mv":
    rejectUnknownOptions(args)
    requireArgs(args, 2, "desk machine rename OLD NEW")
    let oldName = args[0]
    let newName = args[1]
    if machines.anyIt(it.name == newName):
      die("Machine '" & newName & "' already exists")
    for i in 0 .. machines.high:
      if machines[i].name == oldName:
        machines[i].name = newName
        writeMachines(path, machines)
        echo "Machine '" & oldName & "' renamed to '" & newName & "'"
        return
    die("Machine '" & oldName & "' not found")
  of "host", "hosts":
    rejectUnknownOptions(args)
    requireArgs(args, 3, "desk machine host add|remove NAME HOST_OR_IFACE")
    let action = args[0]
    let name = args[1]
    var idx = -1
    for i, machine in machines:
      if machine.name == name:
        idx = i
        break
    if idx < 0:
      die("Machine '" & name & "' not found")
    case action
    of "add":
      for rawHost in args[2 .. ^1]:
        let host = parseHost(rawHost)
        if machines[idx].hosts.anyIt(it.iface == host.iface):
          die("Error: Machine with name " & name & " and interface " &
              host.iface & " already exists")
        machines[idx].hosts.add(host)
      writeMachines(path, machines)
      echo "Machine '" & name & "' hosts updated"
    of "remove", "rm":
      let iface = args[2]
      let before = machines[idx].hosts.len
      machines[idx].hosts = machines[idx].hosts.filterIt(it.iface != iface)
      if machines[idx].hosts.len == before:
        die("Host interface '" & iface & "' not found on machine '" & name & "'")
      writeMachines(path, machines)
      echo "Machine '" & name & "' hosts updated"
    else:
      die("Unknown machine host action: " & action, 2)
  of "pick", "p", "select":
    rejectUnknownOptions(args)
    for machine in mergeMachines(machines):
      for host in machine.hosts:
        echo machine.name & "\t" & machine.username & "\t" & host.ip & "\t" &
            host.port & "\t" & host.iface
  of "connect", "c", "ssh":
    let iface = popValue(args, ["-i", "--interface"])
    let remoteCommand = popValue(args, ["-c", "--command"])
    let dryRun = popFlag(args, ["--dry-run", "--print-command"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "desk machine connect NAME [--interface IFACE] [--command COMMAND] [--dry-run]")
    let name = args[0]
    var machine: Machine
    var hasMachine = false
    for item in mergeMachines(machines):
      if item.name == name:
        machine = item
        hasMachine = true
        break
    if not hasMachine:
      die("Machine '" & name & "' not found")
    var host: Host
    var hasHost = false
    for item in machine.hosts:
      if (iface.len == 0 and not hasHost) or item.iface == iface:
        host = item
        hasHost = true
        if iface.len > 0:
          break
    if not hasHost:
      die("No suitable host found for machine '" & name & "'")
    var connectArgs = sshOptionArgs(machine, host)
    connectArgs.add(machine.username & "@" & host.ip)
    if remoteCommand.len > 0:
      connectArgs.add(remoteCommand)
    if dryRun:
      echo shellDisplay("ssh", connectArgs)
      return
    echo "Connecting to " & name & " via " & host.iface & "..."
    try:
      let process = startProcess("ssh", args = connectArgs,
          options = {poUsePath, poParentStreams})
      let status = process.waitForExit()
      process.close()
      if status != 0:
        quit(status)
    except CatchableError as e:
      die("Unable to start ssh: " & e.msg)
  of "run", "exec", "x":
    handleRun(args)
  of "facts", "info-remote":
    handleFacts(args)
  of "push", "upload":
    handlePush(args)
  of "pull", "download":
    handlePull(args)
  of "tag", "untag":
    let removing = command == "untag"
    rejectUnknownOptions(args)
    requireArgs(args, 2, "desk machine " & command & " NAME TAG...")
    let name = args[0]
    var found = -1
    for i, machine in machines:
      if machine.name == name:
        found = i
        break
    if found < 0:
      die("Machine '" & name & "' not found", 2)
    for tag in args[1 .. ^1]:
      let has = tag in machines[found].tags
      if removing and has:
        machines[found].tags.delete(machines[found].tags.find(tag))
      elif not removing and not has:
        machines[found].tags.add(tag)
    writeMachines(path, machines)
    echo name & ": " & (if machines[found].tags.len >
        0: machines[found].tags.join(", ") else: "no tags")
  of "tunnel", "tunnels", "forward":
    handleTunnel(args)
  of "ssh-config", "config":
    let write = popFlag(args, ["-w", "--write"])
    rejectUnknownOptions(args)
    if args.len > 1:
      die("Usage: desk machine ssh-config [NAME] [--write]", 2)
    let allMachines = mergeMachines(machines)
    if write:
      if args.len > 0:
        die("`desk machine ssh-config --write` regenerates all machines; omit NAME", 2)
      var text = "# Written by desk — `desk machine ssh-config --write` regenerates it.\n" &
          "# Do not edit: change the machine with `desk machine set` instead.\n\n"
      for machine in allMachines:
        text.add(sshConfigFor(machine))
      let sshDir = getHomeDir() / ".ssh"
      createDir(sshDir)
      let target = sshDir / "desk.config"
      writeFile(target, text)
      let mainConfig = sshDir / "config"
      let includeLine = "Include desk.config"
      let existing = if fileExists(mainConfig): readFile(mainConfig) else: ""
      if not existing.contains(includeLine):
        # First line: ssh takes the first value it sees for each option, so an Include added at the
        # bottom loses to anything above it that already matched.
        writeFile(mainConfig, includeLine & "\n\n" & existing)
        echo "Added '" & includeLine & "' to " & mainConfig
      echo "Wrote " & target & " (" & $allMachines.len & " machines)"
      return
    if args.len == 0:
      for machine in allMachines:
        writeSshConfig(machine)
    else:
      let name = args[0]
      for machine in allMachines:
        if machine.name == name:
          writeSshConfig(machine)
          return
      die("Machine '" & name & "' not found")
  of "check", "health":
    let all = popFlag(args, ["--all"])
    let useSsh = popFlag(args, ["--ssh"])
    let defaultTimeout = block:
      let t = appConfig().sshTimeoutMs
      if t > 0: $t else: "1000"
    let timeoutValue = popValue(args, ["--timeout"], defaultTimeout)
    rejectUnknownOptions(args)
    var timeoutMs = 1000
    try:
      timeoutMs = parseInt(timeoutValue)
    except ValueError:
      die("Invalid timeout: " & timeoutValue, 2)
    if timeoutMs < 1:
      die("Invalid timeout: " & timeoutValue, 2)
    if not all:
      requireArgs(args, 1, "desk machine check NAME [--ssh] [--timeout MS]")
    var rows: seq[seq[string]] = @[]
    var failed = false
    for machine in mergeMachines(machines):
      if all or machine.name == args[0]:
        for host in machine.hosts:
          var status: string
          if useSsh:
            # Real auth test (reuses the ControlMaster socket).
            let r = sshReachable(machine, host, timeoutMs)
            status = if r.ok: "auth ok" else: "auth failed"
            if not r.ok:
              failed = true
          else:
            let ok = tcpReachable(host, timeoutMs)
            status = if ok: "reachable" else: "unreachable"
            if not ok:
              failed = true
          rows.add(@[
            machine.name,
            host.iface,
            host.ip,
            host.port,
            status
          ])
    if rows.len == 0:
      if all:
        die("No machines found")
      else:
        die("Machine '" & args[0] & "' not found")
    echo table(@["Machine", "Iface", "IP", "Port", "Status"], rows)
    if failed:
      quit(1)
  of "remove", "r", "rm", "delete":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "desk machine remove NAME")
    let name = args[0]
    let before = machines.len
    machines = machines.filterIt(it.name != name)
    if machines.len == before:
      die("Machine '" & name & "' not found")
    writeMachines(path, machines)
    echo "Machine '" & name & "' removed successfully"
  else:
    die("Unknown machine command: " & command, 2)
