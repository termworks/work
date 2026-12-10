# Machines

Machines store SSH targets and host interfaces, and drive a tight SSH
integration: `connect`, `check --ssh`, and `sync` all reuse one **ControlMaster
socket** per machine+interface, so the first connection stays open for ~60s and
every later operation piggybacks on it (no repeated handshakes).

```sh
desk machine add lab 127.0.0.1:22:local --username "$USER"
desk machine add bastion 10.0.0.5:22:local --username ops \
  --proxy-jump gate.example.com --forward-agent
desk machine ssh-config lab
desk machine connect lab --dry-run
desk machine check lab --ssh --timeout 2000
```

## Per-machine SSH options

- `-J, --proxy-jump PROXY` — SSH `ProxyJump` host (bastion/jump host).
- `-A, --forward-agent` — enable SSH agent forwarding.
- `-k, --key KEY` — identity file.

These are stored on the machine and applied by `connect`, `check --ssh`, the
generated `ssh-config`, and by `sync` (via rsync's `--rsh`).

## Commands

```sh
desk machine add NAME IP[:PORT][:IFACE]... [-u USER] [-k KEY] [-J PROXY] [-A]
desk machine set NAME [-u USER] [-k KEY] [-J PROXY] [-A|--no-forward-agent]
desk machine list [--raw] [--json]
desk machine info NAME
desk machine ssh-config [NAME]          # IdentitiesOnly, StrictHostKeyChecking
                                       # accept-new, ControlMaster, ProxyJump…
desk machine check NAME [--ssh] [--timeout MS]   # TCP by default; --ssh = auth test
desk machine check --all [--ssh]
desk machine connect NAME [--interface IFACE] [--command CMD] [--dry-run]
desk machine host add/remove NAME IP[:PORT][:IFACE]
desk machine rename OLD NEW
desk machine pick
desk machine remove NAME
```

The interface name (the third `IP:PORT:IFACE` field) must be `local` or a real
network interface on this machine — it labels the route, not the remote side.

## `check` vs `check --ssh`

- default (TCP): tests that the host:port is reachable.
- `--ssh`: runs `ssh … -o BatchMode=yes … true` and reports whether SSH
  **authentication** actually succeeds — the right test when "the port is open
  but my key is rejected" is the failure you care about.

## Tags, and addressing a group

A machine can carry tags, and a tag is how a command names a group without listing it — a list goes
stale the moment the fleet changes.

```sh
desk machine add gpu-1 10.0.0.5 --tag gpu --tag lab
desk machine tag gpu-1 cuda
desk machine untag gpu-1 lab
desk machine list                       # the Tags column
```

Every command below takes `NAME`, `--tag TAG` (repeatable), or `--all`.

## Running a command on machines

```sh
desk machine run lab -- uptime
desk machine run --tag gpu -- nvidia-smi --query-gpu=name --format=csv
desk machine run --all --timeout 5000 -- 'systemctl is-active docker'
desk machine run --tag gpu --quiet -- hostname | sort
```

Everything after `--` is handed to the remote shell as one string, so quoting is the remote's
business rather than something that has to survive being split and rejoined here.

Machines are contacted **concurrently** and the output is grouped under the machine that produced
it, in name order — output that reorders itself between two runs cannot be compared, and comparing
two runs is most of why you ran it. `--quiet` drops the headers for piping. The exit status is
non-zero if any machine failed, and `--timeout` bounds the whole thing so one dead host cannot hang
the rest.

`BatchMode` is forced on: nothing here is attached to a terminal, so a machine that wants a
passphrase fails and says so instead of quietly waiting on a prompt nobody can see.

## What a machine is

```sh
desk machine facts --all              # collect once, then read from cache
desk machine facts --all --refresh    # ask again
desk machine facts lab --json
```

One shell script per machine — os, kernel, arch, cpus, memory, disk, uptime — collected in a single
round trip and kept in the data directory. It is not configuration: nobody edits it, and losing it
costs one round trip.

```
 Machine  OS                Arch    CPUs  Memory       Disk               Uptime
 lab      Ubuntu 26.04 LTS  x86_64  24    14Gi / 58Gi  222G / 915G (26%)  up 12 hours
```

## Moving files

```sh
desk machine push ./dist/app lab:/srv/app/          # one or many sources
desk machine push ./config --tag web /etc/myapp/    # the same file to a group
desk machine pull lab:/var/log/app.log ./logs/
desk machine push --dry-run ./big lab:/srv/
```

rsync over the same SSH options everything else uses, so a transfer shares the ControlMaster socket
rather than opening a second connection. The remote side is the argument with the colon, which is
what scp and rsync already taught your fingers.

`pull` takes exactly one machine: two would write to the same local path, and the second would
silently win.

## Port forwards you can name

```sh
desk machine tunnel add db lab --local 5433:localhost:5432
desk machine tunnel add www lab --remote 8080:localhost:80
desk machine tunnel add proxy lab --dynamic 1080
desk machine tunnel start db
desk machine tunnel list
desk machine tunnel stop db
```

A forward is three numbers and a host, typed correctly, every time you want it. Naming one is the
difference between remembering `-L 5433:localhost:5432` and typing `tunnel start db`.

A tunnel gets its **own** ssh connection rather than the shared multiplexed one. With
`ControlMaster` on, the forward is handed to the persistent master and the process desk started
exits — leaving a working tunnel that `list` reports as down and `stop` cannot stop.

`--foreground` runs it in this terminal instead of the background, for when you want to watch it or
kill it with ctrl-c.

## An ssh config for everything else

```sh
desk machine ssh-config            # print it
desk machine ssh-config lab
desk machine ssh-config --write    # install it
```

`--write` puts every machine into `~/.ssh/desk.config` and adds one `Include desk.config` line at
the top of `~/.ssh/config`. After that, `ssh lab`, `scp file lab:/tmp`, `rsync`, and
`git clone lab:/srv/repo.git` all work with no desk in the way.

Each machine gets a block for its bare name, pointing at the route desk would take, and one per
interface for reaching a specific route on purpose. The file is desk's — it is rewritten whole, so
change the machine with `desk machine set` rather than editing it. The `Include` goes first because
ssh takes the first value it sees for each option, so one added at the bottom loses to anything
above it.
