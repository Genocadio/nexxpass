# Environments and the `nxp` command

NexxPass stores a project's environment variables as **Environment**
records, one per project and stage (for example `billing-api` ·
`development`, `billing-api` · `production`). They sync, are encrypted like
every other record, and are edited in the app on macOS and Android. On macOS
the `nxp` command runs a program with a stage's variables in its
environment, so `.env` files with secrets no longer need to sit on disk.

## Records

`RecordType::Environment` with an `EnvironmentData` payload
(`rust/src/vault/records.rs`):

| Field | Meaning |
|---|---|
| `project` | Project name: letters, digits, `-`, `_`, `.`; 1–64 characters, starting with a letter or digit |
| `stage` | Stage name, same rules (`development`, `staging`, `production`, …) |
| `protected` | The `nxp` command asks every time and never remembers approval. New stages named `prod`, `production`, `live`, `prd` or `main` start protected |
| `entries` | The variables, in order |

Each `EnvVar` has `key` (a POSIX name, `[A-Za-z_][A-Za-z0-9_]*`, unique in
the stage), `value`, `secret` (masked in the app; default true), `note` (the
comment lines above it in a `.env`) and `disabled` (kept but not exported,
written as `# KEY=value`). A stage holds at most 1,000 variables; the sync
server's 64 KiB record limit is the practical bound on their size.
`validate_record_payload` refuses invalid names, invalid keys and duplicates
on every save.

Environment records are never offered to autofill (the autofill index skips
them), carry no password for Password Monitor, show only
"project · stage · N variables" in lists and search, and are left out of
CXF exports. The NexxPass JSON export and encrypted backups include them.

Older app versions do not know the type: a record they pull is quarantined
on that device (not lost) until the app is updated.

### Sync

`sync_merge.rs` merges Environment records **per variable**: one device
adding `STRIPE_KEY` while another changes `REDIS_URL` keeps both; a variable
deleted on one side and untouched on the other is deleted; two different
edits to the same variable keep the local one and make a conflicted copy, as
for other fields. `project`, `stage` and `protected` merge like any field.

### `.env` files

`rust/src/vault/env/dotenv.rs` reads `KEY=value`, `export KEY=value`,
single quotes (literal), double quotes (with `\n`, `\t`, `\"`, `\\`, and
real newlines inside), a trailing ` # comment` on an unquoted value, a
`# comment` above a variable (kept as its note), `# KEY=value` (kept,
disabled) and a UTF-8 BOM. A key given twice keeps the last value and is
reported. The writer quotes only when needed and reads back unchanged.

New variables start secret unless the name is plain configuration (`PORT`,
`HOST`, `NODE_ENV`, `LOG_LEVEL`, names ending `_PORT`, `_HOST`, `_LEVEL`,
`_ENABLED`, `_REGION`, …); names with `KEY`, `SECRET`, `TOKEN`, `PASS`,
`DSN`, `PRIVATE` or ending `_URL` / `_URI` always start secret.

### `${VAR}` expansion

When a stage is resolved (`rust/src/vault/env/resolve.rs`), `${NAME}` and
`$NAME` take that stage's own variable, `${NAME:-default}` falls back when
it is missing or empty, and `\$` is a literal `$`. Nothing reaches outside
the stage: no other record, no process environment. A missing name expands
to nothing and is reported; a loop, or nesting deeper than 16, is refused.

## In the app

- **Add → Environment** opens the editor: project, stage (with
  development / staging / production shortcuts), *Protected stage*, and the
  variable list. Each variable has a menu for *Secret*, *Disabled* and
  *Remove*. *Paste .env* merges the clipboard's `.env` into the list; the
  copy button writes the stage as `.env` to the clipboard, which clears
  itself like a copied password.
- The title defaults to "project · stage".
- The detail view lists every variable (secrets masked with a reveal) and
  offers *Copy as .env*.
- The sidebar and dashboard have an **Environments** scope.

## The `nxp` command (macOS)

Turned on in **Settings → Developer** (off by default; the SSH agent shares
the pane). The app then listens on `~/.nxp-cli.sock`, a link to a socket in
its container (the same arrangement as the SSH agent, `docs/ssh-agent.md`).
`nxp` ships inside the app at `NexxPass.app/Contents/MacOS/nxp`.

**Install nxp** makes `~/.local/bin/nxp` a link to it
(`MacOSNxpInstaller` in `MacOSCliAgent.swift`). The sandbox grants exactly
that one file (`/.local/bin/nxp` in both entitlements files), so:

- `~/.local/bin` must exist; if not, the pane shows the `mkdir … && ln -s`
  line to run instead.
- The app replaces only its own link: one to another copy of NexxPass shows
  **Repair**. A file or link it did not make is left alone, with no command
  offered to run over it.
- An app still running from App Translocation (not yet moved to
  Applications) is asked to move first; a link into that copy would break.
- **Uninstall** removes the link again, only when it is NexxPass's own (to
  this copy or an older one). NexxPass, Environments and `.nxp.yml` files
  stay.
- *Use in Terminal* puts `~/.local/bin` on the PATH in the login shell's
  startup file with one switch (see `docs/ssh-agent.md` for the files and
  rules). When it cannot, the `export PATH=…` line is shown with a copy
  button.

Uninstalling removes `~/.local/bin/nxp` only when it is a link into
`NexxPass.app`, never a regular file or someone else's link.

```
nxp init -p billing-api -s development   # writes .nxp.yml (names only)
nxp import .env                          # adds the file's variables to the stage
nxp list                                 # stages of this project (--all for every project)
nxp run -- npm start                     # runs with the default stage
nxp run -s staging --mask -- ./deploy.sh
nxp export -s development --format shell # dotenv | shell | json
nxp diff development production          # names only
nxp status
```

`.nxp.yml` (or `.nxp.yaml`), found in the current folder or the nearest one
above it, holds `project` and `default_stage`. It never holds a value and is
meant to be committed. Only flat `key: value` lines are read. `-p` and `-s`
(or `$NXP_STAGE`) override it.

`nxp run` replaces itself with the command (`exec`), so signals, the
terminal and the exit status are the command's own and no copy of the values
stays in a waiting process. The stage's variables win over ones already set,
and `NXP_PROJECT` / `NXP_STAGE` are set too. With `--mask`, `nxp` stays as
the parent and copies the command's output, replacing secret values of four
characters or more with `****`. It catches values printed as-is only (not
base64, URL- or JSON-escaped forms, nor a value split across an 8 KiB
read); it guards logs against accidents and is not a security boundary.
Ctrl-C reaches the command; a SIGTERM sent to `nxp` alone ends the wrapper.

### Protocol (v1)

Each message is one JSON object framed by a 4-byte big-endian length (at most
1 MiB). Requests carry `"v": 1` and `"op"`; replies carry `"ok"` and either
the result or `"error"` (a stable code) and `"message"`. A client newer than
the app gets `version`.

| `op` | Fields | Answer | Prompt |
|---|---|---|---|
| `status` | — | `unlocked` | never |
| `list` | — | `stages`: project, stage, protected, variable count | never |
| `diff` | `project`, `a`, `b` | `only_in_a`, `only_in_b`, `different`, `same` (names) | never |
| `get` | `project`, `stage`, `purpose` (`run` / `export`), `command` | `vars` (key, value, secret), `missing` | yes |
| `import` | `project`, `stage`, `dotenv` | `created`, `added`, `changed`, `warnings` | always |

Error codes: `disabled`, `locked`, `malformed`, `version`, `not_found`,
`denied`, `empty`, `unsupported`, `failed`.

### Security properties

- **Off by default**, macOS only. A locked vault answers only `status`.
- **Same user only**: the socket is `0600` and every connection is checked
  with `getpeereid`; at most 64 connections at once.
- **Values need approval.** `get` shows the system Touch ID / password
  prompt naming the program and its parent (from the kernel, not the
  client), the folder it runs in (the kernel's view of its working
  directory), the command line it claims, the stage and the number of
  variables. Client text is shown on one line with control and
  bidirectional characters removed.
- **Approvals are narrow.** An approved `get` is remembered for one project,
  stage, folder, program path and purpose, for 15 minutes by default (or
  every time, or until lock), and forgotten when the vault locks. A
  protected stage is never remembered; `import` always asks.
- **Names are not secret here.** `list` and `diff` answer any same-user
  process while the vault is unlocked, as `ssh-add -L` does for public keys.
- **`.nxp.yml` is untrusted.** It can only name a project and stage; it
  cannot run anything, and the prompt shows what was asked for.
- `nxp` has no vault crypto and no entitlements; it is signed on its own
  (`macos/build_nxp_cli.sh`), like the browser's native host.

## Files

- `rust/src/vault/records.rs`: `EnvironmentData`, `EnvVar`
- `rust/src/vault/env/`: validation and diff (`mod.rs`), `.env`
  (`dotenv.rs`), expansion (`resolve.rs`)
- `rust/src/vault/sync_merge.rs`: `merge_environment`
- `rust/src/api/env.rs`: bridge surface; tests in `rust/src/tests/env_tests.rs`
- `lib/features/env/`: the editor (`EnvDraft`, `EnvironmentFields`)
- `lib/features/cli_agent/`: protocol, policy (`CliAgentService`) and the
  settings pane
- `macos/Runner/MacOSSocketAgent.swift`: the socket shared with the SSH
  agent; `MacOSCliAgent.swift` configures it for `~/.nxp-cli.sock`
- `cli/`: the `nxp` command (`cargo test` there)
