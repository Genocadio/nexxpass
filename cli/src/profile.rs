//! `.nxp.yml`: which project a folder belongs to and its default stage.
//! It names things and never holds a value, so it is safe to commit.
//!
//! Only flat `key: value` lines are read (a small subset of YAML), so a
//! hostile file can do nothing but name a project and stage; the app still
//! asks before any value leaves the vault.

use std::path::{Path, PathBuf};

pub const FILE_NAMES: [&str; 2] = [".nxp.yml", ".nxp.yaml"];

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Profile {
    pub project: String,
    pub default_stage: String,
    /// Where it was read from.
    pub path: PathBuf,
}

/// The nearest `.nxp.yml` in `start` or a folder above it.
pub fn find(start: &Path) -> Option<Profile> {
    let mut dir = Some(start);
    while let Some(d) = dir {
        for name in FILE_NAMES {
            let path = d.join(name);
            if let Ok(text) = std::fs::read_to_string(&path) {
                let mut p = parse(&text);
                p.path = path;
                return Some(p);
            }
        }
        dir = d.parent();
    }
    None
}

pub fn parse(text: &str) -> Profile {
    let mut p = Profile::default();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once(':') else {
            continue;
        };
        let value = value
            .split(" #")
            .next()
            .unwrap_or("")
            .trim()
            .trim_matches(|c| c == '"' || c == '\'')
            .to_string();
        match key.trim() {
            "project" => p.project = value,
            "default_stage" | "stage" => p.default_stage = value,
            _ => {}
        }
    }
    p
}

pub fn render(project: &str, stage: &str) -> String {
    format!(
        "# NexxPass environment profile (docs: nxp help).\n\
         # Names only, never values: safe to commit.\n\
         project: {project}\n\
         default_stage: {stage}\n"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_it_writes() {
        let p = parse(&render("billing-api", "development"));
        assert_eq!(p.project, "billing-api");
        assert_eq!(p.default_stage, "development");
    }

    #[test]
    fn tolerates_quotes_comments_and_unknown_keys() {
        let p = parse("# x\nproject: \"shop\"  # main app\nextra: 1\nstage: 'qa'\n");
        assert_eq!(p.project, "shop");
        assert_eq!(p.default_stage, "qa");
    }

    #[test]
    fn finds_the_nearest_file_upwards() {
        let root = std::env::temp_dir().join(format!("nxp-test-{}", std::process::id()));
        let deep = root.join("a/b");
        std::fs::create_dir_all(&deep).ok();
        std::fs::write(root.join(".nxp.yml"), render("p", "dev")).ok();
        let found = find(&deep).map(|p| p.project);
        std::fs::remove_dir_all(&root).ok();
        assert_eq!(found.as_deref(), Some("p"));
    }
}
