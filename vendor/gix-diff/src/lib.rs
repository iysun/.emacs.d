use emacs::{defun, Env, Result};
use similar::DiffOp;
use std::path::{Path, PathBuf};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "gix-diff")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn err<E: std::fmt::Display>(e: E) -> emacs::Error {
    emacs::Error::msg(e.to_string())
}

fn absolute(p: &Path) -> std::result::Result<PathBuf, emacs::Error> {
    if p.is_absolute() {
        Ok(p.to_path_buf())
    } else {
        Ok(std::env::current_dir().map_err(err)?.join(p))
    }
}

/// Return a JSON array of hunks comparing TEXT (current buffer) against
/// the git baseline of FILE. REV nil => index (`:path`); otherwise `REV:path`.
#[defun]
fn hunks(file: String, text: String, rev: Option<String>) -> Result<String> {
    let p = absolute(Path::new(&file))?;
    let parent = p.parent().ok_or_else(|| err("no parent directory"))?;
    let name = p.file_name().ok_or_else(|| err("no file name"))?;
    let canon_parent = std::fs::canonicalize(parent).map_err(err)?;
    let canon_file = canon_parent.join(name);

    let repo = gix::discover(&canon_parent).map_err(|e| err(format!("discover: {e}")))?;
    let wd = repo.workdir().ok_or_else(|| err("bare repository"))?;
    let canon_wd = std::fs::canonicalize(wd).map_err(err)?;
    let rel = canon_file
        .strip_prefix(&canon_wd)
        .map_err(|_| err("file is outside worktree"))?;
    let rel = rel.to_string_lossy().replace('\\', "/");

    let spec = match rev.as_deref() {
        Some(r) if !r.is_empty() => format!("{r}:{rel}"),
        _ => format!(":{rel}"),
    };
    let id = repo
        .rev_parse_single(spec.as_str())
        .map_err(|e| err(format!("rev-parse {spec:?}: {e}")))?;
    let obj = repo.find_object(id).map_err(err)?;
    let blob = obj
        .try_into_blob()
        .map_err(|_| err(format!("{spec} is not a blob")))?;

    let old = String::from_utf8_lossy(&blob.data).replace("\r\n", "\n");
    let new = text.replace("\r\n", "\n");

    let diff = similar::TextDiff::from_lines(old.as_str(), new.as_str());
    let mut hunks: Vec<String> = Vec::new();
    for op in diff.ops() {
        if matches!(op, DiffOp::Equal { .. }) {
            continue;
        }
        let (old_range, new_range) = (op.old_range(), op.new_range());
        hunks.push(format!(
            "{{\"old_start\":{},\"old_lines\":{},\"new_start\":{},\"new_lines\":{}}}",
            old_range.start + 1,
            old_range.len(),
            new_range.start + 1,
            new_range.len()
        ));
    }
    Ok(format!("[{}]", hunks.join(",")))
}
