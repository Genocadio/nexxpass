//! `nxp`: run a command with a project's environment variables from the
//! NexxPass app, without writing them to disk (`docs/cli-env.md`).

mod client;
mod mask;
mod output;
mod profile;

use std::path::Path;
use std::process::{Command, ExitCode};

use serde_json::{json, Map, Value};

use client::{call, Failure};

const HELP: &str = "\
nxp: environment variables from NexxPass

USAGE
  nxp run [-s STAGE] [-p PROJECT] [--mask] -- COMMAND [ARGS...]
  nxp list [--all]
  nxp export [-s STAGE] [-p PROJECT] [--format dotenv|shell|json]
  nxp diff STAGE_A STAGE_B [-p PROJECT]
  nxp import FILE [-s STAGE] [-p PROJECT]
  nxp init [-p PROJECT] [-s STAGE]
  nxp status

The project and stage come from the nearest .nxp.yml (made by `nxp init`;
names only, safe to commit), unless -p / -s are given.

NexxPass must be open with Settings → Command Line turned on. It asks with
Touch ID before values leave the vault; protected stages ask every time.

  run      Start COMMAND with the stage's variables added to its
           environment (they win over variables already set). Nothing is
           written to disk. --mask replaces secret values in the command's
           output with ****; it only catches values printed as-is.
  export   Print the variables (dotenv by default). The output holds
           secrets: pipe it somewhere safe, never into a file you commit.
  diff     Compare two stages by variable name; no values are shown.
  import   Add a .env file's variables to a stage (made if new).
";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match dispatch(&args) {
        Ok(code) => code,
        Err(f) => {
            eprintln!("nxp: {}", f.message);
            ExitCode::from(if f.code == "usage" { 2 } else { 1 })
        }
    }
}

/// Options shared by the commands.
#[derive(Default)]
struct Opts {
    project: Option<String>,
    stage: Option<String>,
    mask: bool,
    all: bool,
    format: Option<String>,
    positional: Vec<String>,
    command: Vec<String>,
}

fn parse_opts(args: &[String]) -> Result<Opts, Failure> {
    let mut o = Opts::default();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut value = |name: &str| {
            it.next()
                .cloned()
                .ok_or_else(|| Failure::new("usage", format!("{name} needs a value")))
        };
        match a.as_str() {
            "--" => {
                o.command = it.cloned().collect();
                break;
            }
            "-s" | "--stage" | "--env" | "-e" => o.stage = Some(value(a)?),
            "-p" | "--project" => o.project = Some(value(a)?),
            "--format" | "-f" => o.format = Some(value(a)?),
            "--mask" => o.mask = true,
            "--all" | "-a" => o.all = true,
            s if s.starts_with('-') && s.len() > 1 => {
                return Err(Failure::new(
                    "usage",
                    format!("unknown option {s}; see `nxp help`"),
                ))
            }
            _ => o.positional.push(a.clone()),
        }
    }
    Ok(o)
}

/// The project and stage to use: flags first, then `.nxp.yml`.
fn target(o: &Opts) -> Result<(String, String), Failure> {
    let cwd = std::env::current_dir().unwrap_or_default();
    let prof = profile::find(&cwd).unwrap_or_default();
    let project = o.project.clone().unwrap_or(prof.project);
    let stage = o
        .stage
        .clone()
        .or_else(|| std::env::var("NXP_STAGE").ok().filter(|s| !s.is_empty()))
        .unwrap_or(prof.default_stage);
    if project.is_empty() {
        return Err(Failure::new(
            "usage",
            "no project: run `nxp init` here, or pass -p PROJECT",
        ));
    }
    if stage.is_empty() {
        return Err(Failure::new("usage", "no stage: pass -s STAGE"));
    }
    Ok((project, stage))
}

fn dispatch(args: &[String]) -> Result<ExitCode, Failure> {
    let Some(cmd) = args.first() else {
        print!("{HELP}");
        return Ok(ExitCode::from(2));
    };
    let o = parse_opts(&args[1..])?;
    match cmd.as_str() {
        "help" | "-h" | "--help" => {
            print!("{HELP}");
            Ok(ExitCode::SUCCESS)
        }
        "version" | "-V" | "--version" => {
            println!(
                "nxp {} (protocol {})",
                env!("CARGO_PKG_VERSION"),
                client::PROTOCOL
            );
            Ok(ExitCode::SUCCESS)
        }
        "status" => status(),
        "list" | "ls" => list(&o),
        "run" => run(&o),
        "export" | "print" => export(&o),
        "diff" => diff(&o),
        "import" => import(&o),
        "init" => init(&o),
        other => Err(Failure::new(
            "usage",
            format!("unknown command {other}; see `nxp help`"),
        )),
    }
}

fn status() -> Result<ExitCode, Failure> {
    let r = call("status", json!({}))?;
    let unlocked = r.get("unlocked").and_then(Value::as_bool).unwrap_or(false);
    println!(
        "NexxPass is running; the vault is {}.",
        if unlocked { "unlocked" } else { "locked" }
    );
    if let Some(p) = profile::find(&std::env::current_dir().unwrap_or_default()) {
        println!(
            "{}: project {}, default stage {}",
            p.path.display(),
            p.project,
            p.default_stage
        );
    }
    Ok(ExitCode::SUCCESS)
}

fn list(o: &Opts) -> Result<ExitCode, Failure> {
    let r = call("list", json!({}))?;
    let only = if o.all {
        None
    } else {
        o.project.clone().or_else(|| {
            profile::find(&std::env::current_dir().unwrap_or_default()).map(|p| p.project)
        })
    };
    let stages = r
        .get("stages")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let rows: Vec<&Value> = stages
        .iter()
        .filter(|s| only.as_deref().is_none_or(|p| s["project"] == p))
        .collect();
    if rows.is_empty() {
        println!(
            "No stages{}.",
            only.map(|p| format!(" for {p}")).unwrap_or_default()
        );
        return Ok(ExitCode::SUCCESS);
    }
    for s in rows {
        println!(
            "{:<24} {:<16} {:>3} variable(s){}",
            s["project"].as_str().unwrap_or(""),
            s["stage"].as_str().unwrap_or(""),
            s["variables"].as_u64().unwrap_or(0),
            if s["protected"] == true {
                "  protected"
            } else {
                ""
            }
        );
    }
    Ok(ExitCode::SUCCESS)
}

/// The resolved variables of a stage, after the app's approval.
fn fetch(o: &Opts, purpose: &str, command: &str) -> Result<Map<String, Value>, Failure> {
    let (project, stage) = target(o)?;
    call(
        "get",
        json!({"project": project, "stage": stage, "purpose": purpose, "command": command}),
    )
}

fn pairs(r: &Map<String, Value>) -> Vec<(String, String, bool)> {
    r.get("vars")
        .and_then(Value::as_array)
        .map(|vars| {
            vars.iter()
                .filter_map(|v| {
                    Some((
                        v.get("key")?.as_str()?.to_string(),
                        v.get("value")?.as_str()?.to_string(),
                        v.get("secret").and_then(Value::as_bool).unwrap_or(true),
                    ))
                })
                .collect()
        })
        .unwrap_or_default()
}

fn warn_missing(r: &Map<String, Value>) {
    if let Some(missing) = r.get("missing").and_then(Value::as_array) {
        let names: Vec<&str> = missing.iter().filter_map(Value::as_str).collect();
        if !names.is_empty() {
            eprintln!("nxp: warning: referenced but not set: {}", names.join(", "));
        }
    }
}

fn run(o: &Opts) -> Result<ExitCode, Failure> {
    let Some((program, rest)) = o.command.split_first() else {
        return Err(Failure::new("usage", "nothing to run: nxp run -- COMMAND"));
    };
    let shown = o.command.join(" ");
    let r = fetch(o, "run", &shown)?;
    warn_missing(&r);
    let vars = pairs(&r);
    let mut cmd = Command::new(program);
    cmd.args(rest);
    for (k, v, _) in &vars {
        cmd.env(k, v);
    }
    if let (Some(p), Some(s)) = (r.get("project"), r.get("stage")) {
        cmd.env("NXP_PROJECT", p.as_str().unwrap_or(""));
        cmd.env("NXP_STAGE", s.as_str().unwrap_or(""));
    }
    if o.mask {
        let secrets: Vec<String> = vars
            .iter()
            .filter(|(_, v, secret)| *secret && v.len() >= 4)
            .map(|(_, v, _)| v.clone())
            .collect();
        return mask::run_masked(cmd, secrets);
    }
    // Become the command: signals, the terminal and the exit status are its
    // own, and no copy of the values stays in a waiting nxp process.
    use std::os::unix::process::CommandExt;
    let err = cmd.exec();
    Err(Failure::new(
        "exec",
        format!("could not start {program}: {err}"),
    ))
}

fn export(o: &Opts) -> Result<ExitCode, Failure> {
    let r = fetch(o, "export", "")?;
    warn_missing(&r);
    let vars = pairs(&r);
    let text = match o.format.as_deref().unwrap_or("dotenv") {
        "dotenv" | "env" => output::dotenv(&vars),
        "shell" | "sh" => output::shell(&vars),
        "json" => output::json(&vars),
        other => {
            return Err(Failure::new(
                "usage",
                format!("unknown format {other}: use dotenv, shell or json"),
            ))
        }
    };
    print!("{text}");
    Ok(ExitCode::SUCCESS)
}

fn diff(o: &Opts) -> Result<ExitCode, Failure> {
    let [a, b] = o.positional.as_slice() else {
        return Err(Failure::new("usage", "nxp diff STAGE_A STAGE_B"));
    };
    let project = target(&Opts {
        stage: Some(a.clone()),
        project: o.project.clone(),
        ..Default::default()
    })?
    .0;
    let r = call("diff", json!({"project": project, "a": a, "b": b}))?;
    let names = |k: &str| -> Vec<String> {
        r.get(k)
            .and_then(Value::as_array)
            .map(|v| {
                v.iter()
                    .filter_map(Value::as_str)
                    .map(String::from)
                    .collect()
            })
            .unwrap_or_default()
    };
    let (only_a, only_b, diff) = (names("only_in_a"), names("only_in_b"), names("different"));
    for k in &only_a {
        println!("- {k:<32} only in {a}");
    }
    for k in &only_b {
        println!("+ {k:<32} only in {b}");
    }
    for k in &diff {
        println!("~ {k:<32} differs");
    }
    println!("{} the same", names("same").len());
    Ok(
        if only_a.is_empty() && only_b.is_empty() && diff.is_empty() {
            ExitCode::SUCCESS
        } else {
            ExitCode::from(1)
        },
    )
}

fn import(o: &Opts) -> Result<ExitCode, Failure> {
    let [file] = o.positional.as_slice() else {
        return Err(Failure::new("usage", "nxp import FILE [-s STAGE]"));
    };
    let text = std::fs::read_to_string(file)
        .map_err(|e| Failure::new("io", format!("could not read {file}: {e}")))?;
    let (project, stage) = target(o)?;
    let r = call(
        "import",
        json!({"project": project, "stage": stage, "dotenv": text}),
    )?;
    let n = |k: &str| r.get(k).and_then(Value::as_u64).unwrap_or(0);
    let created = r.get("created") == Some(&Value::Bool(true));
    println!(
        "{} {project} · {stage}: {} added, {} changed.",
        if created { "Created" } else { "Updated" },
        n("added"),
        n("changed")
    );
    if let Some(w) = r.get("warnings").and_then(Value::as_array) {
        for line in w.iter().filter_map(Value::as_str) {
            eprintln!("nxp: {line}");
        }
    }
    println!("The file is still on disk; delete it once you have checked the import.");
    Ok(ExitCode::SUCCESS)
}

fn init(o: &Opts) -> Result<ExitCode, Failure> {
    let cwd = std::env::current_dir().unwrap_or_default();
    let path = cwd.join(profile::FILE_NAMES[0]);
    if path.exists() {
        return Err(Failure::new(
            "exists",
            format!("{} already exists", path.display()),
        ));
    }
    let project = o.project.clone().unwrap_or_else(|| folder_name(&cwd));
    let stage = o.stage.clone().unwrap_or_else(|| "development".into());
    std::fs::write(&path, profile::render(&project, &stage))
        .map_err(|e| Failure::new("io", format!("could not write {}: {e}", path.display())))?;
    println!(
        "Wrote {} (project {project}, stage {stage}).",
        path.display()
    );
    println!("Commit it; add values in NexxPass or with `nxp import .env`.");
    Ok(ExitCode::SUCCESS)
}

/// A project name from a folder name, in the characters the app accepts.
fn folder_name(dir: &Path) -> String {
    let raw = dir
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project");
    let cleaned: String = raw
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "-_.".contains(c) {
                c
            } else {
                '-'
            }
        })
        .collect();
    let trimmed = cleaned.trim_start_matches(['-', '_', '.']);
    if trimmed.is_empty() {
        "project".into()
    } else {
        trimmed.chars().take(64).collect()
    }
}
