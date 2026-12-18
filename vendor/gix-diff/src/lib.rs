use emacs::{defun, Env, Result};
use gix::ObjectId;
use similar::DiffOp;
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Mutex, OnceLock};

emacs::plugin_is_GPL_compatible!();

#[emacs::module(name = "gix-diff")]
fn init(_: &Env) -> Result<()> {
    Ok(())
}

fn err<E: std::fmt::Display>(e: E) -> emacs::Error {
    emacs::Error::msg(e.to_string())
}

enum RequestState {
    Pending,
    Done(String),
    Failed(String),
}

fn requests() -> &'static Mutex<HashMap<i64, RequestState>> {
    static REQUESTS: OnceLock<Mutex<HashMap<i64, RequestState>>> = OnceLock::new();
    REQUESTS.get_or_init(|| Mutex::new(HashMap::new()))
}

static NEXT_REQUEST_ID: AtomicI64 = AtomicI64::new(1);

fn spawn_request<F>(task: F) -> i64
where
    F: FnOnce() -> Result<String> + Send + 'static,
{
    let id = NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut map) = requests().lock() {
        map.insert(id, RequestState::Pending);
    }
    std::thread::spawn(move || {
        let state = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(task)) {
            Ok(Ok(value)) => RequestState::Done(value),
            Ok(Err(error)) => RequestState::Failed(error.to_string()),
            Err(_) => RequestState::Failed("gix-diff worker panicked".to_string()),
        };
        if let Ok(mut map) = requests().lock() {
            if let Some(slot) = map.get_mut(&id) {
                *slot = state;
            }
        }
    });
    id
}

/// Poll a request created by an async function.
/// Returns "0" while pending, "1" + result on success, "2" + error on failure.
#[defun]
fn poll(id: i64) -> Result<String> {
    let mut map = requests().lock().map_err(|_| err("request lock poisoned"))?;
    match map.get(&id) {
        None => return Ok("2unknown request".to_string()),
        Some(RequestState::Pending) => return Ok("0".to_string()),
        Some(_) => {}
    }
    match map.remove(&id).expect("request disappeared") {
        RequestState::Done(value) => Ok(format!("1{value}")),
        RequestState::Failed(message) => Ok(format!("2{message}")),
        RequestState::Pending => unreachable!(),
    }
}

/// Cancel a pending request, dropping its result when the worker finishes.
#[defun]
fn cancel(id: i64) -> Result<bool> {
    let removed = requests()
        .lock()
        .map(|mut map| map.remove(&id).is_some())
        .unwrap_or(false);
    Ok(removed)
}

fn absolute(p: &Path) -> std::result::Result<PathBuf, emacs::Error> {
    if p.is_absolute() {
        Ok(p.to_path_buf())
    } else {
        Ok(std::env::current_dir().map_err(err)?.join(p))
    }
}

fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn option_json(s: Option<&str>) -> String {
    match s {
        Some(s) => json_str(s),
        None => "null".to_string(),
    }
}

fn open_repo_for(file: &str) -> std::result::Result<(gix::Repository, String), emacs::Error> {
    let p = absolute(Path::new(file))?;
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
    Ok((repo, rel))
}

fn baseline_text(
    repo: &gix::Repository,
    rel: &str,
    rev: Option<&str>,
) -> std::result::Result<String, emacs::Error> {
    let spec = match rev {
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
    Ok(String::from_utf8_lossy(&blob.data).replace("\r\n", "\n"))
}

fn commit_fields(commit: &gix::Commit<'_>) -> (String, String, i64, String, String) {
    let author = commit.author().ok();
    let name = author
        .as_ref()
        .map(|a| String::from_utf8_lossy(a.name.as_ref()).trim().to_string())
        .unwrap_or_default();
    let email = author
        .as_ref()
        .map(|a| String::from_utf8_lossy(a.email.as_ref()).trim().to_string())
        .unwrap_or_default();
    let time = author.as_ref().map(|a| a.seconds()).unwrap_or_default();
    let message = commit
        .message()
        .map(|m| String::from_utf8_lossy(m.summary().as_ref()).to_string())
        .unwrap_or_default();
    let full = commit
        .message_raw()
        .map(|m| String::from_utf8_lossy(m).trim().to_string())
        .unwrap_or_default();
    (name, email, time, message, full)
}

fn collect_refs(repo: &gix::Repository) -> HashMap<ObjectId, Vec<String>> {
    let mut refs: HashMap<ObjectId, Vec<String>> = HashMap::new();
    let Ok(platform) = repo.references() else {
        return refs;
    };
    let Ok(iter) = platform.all() else {
        return refs;
    };
    for r in iter.flatten() {
        let mut r = r;
        let name = String::from_utf8_lossy(r.name().shorten().as_ref()).to_string();
        if name == "HEAD" {
            continue;
        }
        if let Ok(id) = r.peel_to_id() {
            refs.entry(id.detach()).or_default().push(name);
        }
    }
    for names in refs.values_mut() {
        names.sort();
        names.dedup();
    }
    refs
}

fn commit_json(
    id: ObjectId,
    author: &str,
    email: &str,
    time: i64,
    summary: &str,
    full: &str,
    parents: &[String],
    refs: &[String],
) -> String {
    let id_str = id.to_string();
    let short = &id_str[..id_str.len().min(7)];
    let parents_json: Vec<String> = parents.iter().map(|p| json_str(p)).collect();
    let refs_json: Vec<String> = refs.iter().map(|r| json_str(r)).collect();
    format!(
        "{{\"id\":{},\"short\":{},\"author\":{},\"email\":{},\"time\":{},\"summary\":{},\"message\":{},\"parents\":[{}],\"refs\":[{}]}}",
        json_str(&id_str),
        json_str(short),
        json_str(author),
        json_str(email),
        time,
        json_str(summary),
        json_str(full),
        parents_json.join(","),
        refs_json.join(",")
    )
}

/// Return a JSON array of hunks comparing TEXT (current buffer) against
/// the git baseline of FILE. REV nil => index (`:path`); otherwise `REV:path`.
fn hunks_impl(file: String, text: String, rev: Option<String>) -> Result<String> {
    let (repo, rel) = open_repo_for(&file)?;
    let old = baseline_text(&repo, &rel, rev.as_deref())?;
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

#[defun]
fn hunks(file: String, text: String, rev: Option<String>) -> Result<String> {
    hunks_impl(file, text, rev)
}

#[defun]
fn hunks_async(file: String, text: String, rev: Option<String>) -> Result<i64> {
    Ok(spawn_request(move || hunks_impl(file, text, rev)))
}

/// Return a unified diff string comparing TEXT against the baseline of FILE.
fn patch_impl(file: String, text: String, rev: Option<String>) -> Result<String> {
    let (repo, rel) = open_repo_for(&file)?;
    let old = baseline_text(&repo, &rel, rev.as_deref())?;
    let new = text.replace("\r\n", "\n");
    let diff = similar::TextDiff::from_lines(old.as_str(), new.as_str());
    let a = format!("a/{rel}");
    let b = format!("b/{rel}");
    Ok(diff
        .unified_diff()
        .context_radius(3)
        .header(&a, &b)
        .to_string())
}

#[defun]
fn patch(file: String, text: String, rev: Option<String>) -> Result<String> {
    patch_impl(file, text, rev)
}

#[defun]
fn patch_async(file: String, text: String, rev: Option<String>) -> Result<i64> {
    Ok(spawn_request(move || patch_impl(file, text, rev)))
}

fn shallow_since(repo: &gix::Repository) -> Option<gix::date::Time> {
    let shallow = repo.shallow_commits().ok().flatten()?;
    let mut max_seconds: Option<i64> = None;
    for id in shallow.iter() {
        if let Ok(commit) = repo.find_commit(id.to_owned()) {
            if let Ok(time) = commit.time() {
                max_seconds = Some(max_seconds.map_or(time.seconds, |m| m.max(time.seconds)));
            }
        }
    }
    max_seconds.map(|seconds| gix::date::Time {
        seconds: seconds.saturating_add(1),
        offset: 0,
    })
}

/// Return whole-file blame entries as JSON. With REV nil, blame TEXT as the
/// worktree content of FILE; otherwise blame FILE at REV.
fn blame_impl(file: String, text: String, rev: Option<String>) -> Result<String> {
    let (repo, rel) = open_repo_for(&file)?;
    let (start, _head) = match rev.as_deref() {
        Some(r) if !r.is_empty() => {
            let id = repo
                .rev_parse_single(r)
                .map_err(|e| err(format!("rev-parse {r:?}: {e}")))?;
            (gix::blame::Start::Commit(id.detach()), None)
        }
        _ => {
            let head = repo
                .head_id()
                .map_err(|e| err(format!("HEAD: {e}")))?
                .detach();
            let contents = text.replace("\r\n", "\n").into_bytes();
            (
                gix::blame::Start::Contents {
                    first_suspect: head,
                    contents: std::borrow::Cow::Owned(contents),
                },
                Some(head),
            )
        }
    };
    let shallow_since = shallow_since(&repo);
    let options = gix::blame::Options {
        since: shallow_since,
        ..Default::default()
    };
    let cache = repo.commit_graph_if_enabled().map_err(err)?;
    let mut resource_cache = repo.diff_resource_cache_for_tree_diff().map_err(err)?;
    let outcome = gix::blame::file(
        &repo.objects,
        start,
        cache,
        &mut resource_cache,
        gix::bstr::BStr::new(rel.as_bytes()),
        options,
    )
    .map_err(|e| err(format!("blame: {e}")))?;

    let mut commit_cache: HashMap<ObjectId, (String, String, i64, String, String)> = HashMap::new();
    let mut entries: Vec<String> = Vec::new();
    for entry in outcome.entries {
        let uncommitted = entry.commit_id.is_null();
        let (author, email, time, summary, message) = if uncommitted {
            (
                "You".to_string(),
                String::new(),
                0i64,
                "Uncommitted changes".to_string(),
                "Uncommitted changes".to_string(),
            )
        } else if let Some(info) = commit_cache.get(&entry.commit_id) {
            info.clone()
        } else {
            let (a, e, t, m, full) = match repo.find_commit(entry.commit_id) {
                Ok(c) => commit_fields(&c),
                Err(_) => (
                    String::new(),
                    String::new(),
                    0,
                    String::new(),
                    String::new(),
                ),
            };
            let info = (a, e, t, m, full);
            commit_cache.insert(entry.commit_id, info.clone());
            info
        };
        let id_str = entry.commit_id.to_string();
        let short = &id_str[..id_str.len().min(7)];
        entries.push(format!(
            "{{\"start\":{},\"lines\":{},\"commit\":{},\"short\":{},\"author\":{},\"email\":{},\"time\":{},\"summary\":{},\"message\":{},\"uncommitted\":{}}}",
            entry.start_in_blamed_file + 1,
            entry.len.get(),
            json_str(&id_str),
            json_str(short),
            json_str(&author),
            json_str(&email),
            time,
            json_str(&summary),
            json_str(&message),
            if uncommitted { "true" } else { "false" }
        ));
    }
    Ok(format!("[{}]", entries.join(",")))
}

#[defun]
fn blame(file: String, text: String, rev: Option<String>) -> Result<String> {
    blame_impl(file, text, rev)
}

#[defun]
fn blame_async(file: String, text: String, rev: Option<String>) -> Result<i64> {
    Ok(spawn_request(move || blame_impl(file, text, rev)))
}

/// Return repository status as a JSON object with root, branch, head and entries.
fn status_impl(dir: String) -> Result<String> {
    let p = absolute(Path::new(&dir))?;
    let repo = gix::discover(&p).map_err(|e| err(format!("discover: {e}")))?;
    let workdir = repo.workdir().ok_or_else(|| err("bare repository"))?;
    let root = std::fs::canonicalize(workdir).map_err(err)?;
    let (branch, head) = match repo.head() {
        Ok(h) => {
            let branch = h
                .referent_name()
                .map(|n| String::from_utf8_lossy(n.shorten().as_ref()).to_string())
                .filter(|n| n != "HEAD");
            let head = h.id().map(|id| id.detach().to_string()).unwrap_or_default();
            (branch, head)
        }
        Err(_) => (None, String::new()),
    };

    let mut map: BTreeMap<String, [Option<String>; 2]> = BTreeMap::new();
    let platform = repo
        .status(gix::progress::Discard)
        .map_err(err)?
        .untracked_files(gix::status::UntrackedFiles::Files)
        .tree_index_track_renames(gix::status::tree_index::TrackRenames::Disabled);
    let iter = platform.into_iter(Vec::new()).map_err(err)?;
    for item in iter {
        let item = item.map_err(err)?;
        match item {
            gix::status::Item::TreeIndex(change) => {
                use gix::diff::index::ChangeRef;
                let (code, path) = match change {
                    ChangeRef::Addition { location, .. } => ("A", location),
                    ChangeRef::Deletion { location, .. } => ("D", location),
                    ChangeRef::Modification { location, .. } => ("M", location),
                    ChangeRef::Rewrite { location, copy, .. } => {
                        (if copy { "C" } else { "R" }, location)
                    }
                };
                let key = path.to_string();
                map.entry(key).or_insert([None, None])[0] = Some(code.to_string());
            }
            gix::status::Item::IndexWorktree(item) => {
                use gix::status::plumbing::index_as_worktree_with_renames::Summary;
                let Some(summary) = item.summary() else {
                    continue;
                };
                let code = match summary {
                    Summary::Added => "?",
                    Summary::Removed => "D",
                    Summary::Modified | Summary::TypeChange => "M",
                    Summary::Renamed => "R",
                    Summary::Copied => "C",
                    Summary::IntentToAdd => "A",
                    Summary::Conflict => "U",
                };
                let key = item.rela_path().to_string();
                map.entry(key).or_insert([None, None])[1] = Some(code.to_string());
            }
        }
    }
    let entries: Vec<String> = map
        .into_iter()
        .map(|(path, [staged, worktree])| {
            format!(
                "{{\"path\":{},\"staged\":{},\"worktree\":{}}}",
                json_str(&path),
                option_json(staged.as_deref()),
                option_json(worktree.as_deref())
            )
        })
        .collect();
    Ok(format!(
        "{{\"root\":{},\"branch\":{},\"head\":{},\"entries\":[{}]}}",
        json_str(&root.to_string_lossy()),
        option_json(branch.as_deref()),
        json_str(&head),
        entries.join(",")
    ))
}

#[defun]
fn status(dir: String) -> Result<String> {
    status_impl(dir)
}

#[defun]
fn status_async(dir: String) -> Result<i64> {
    Ok(spawn_request(move || status_impl(dir)))
}

fn walk_commits(
    repo: &gix::Repository,
    rev: Option<&str>,
    limit: usize,
    query: Option<&str>,
) -> std::result::Result<Vec<(ObjectId, Vec<ObjectId>, String, String, i64, String, String)>, emacs::Error> {
    let spec = rev.filter(|r| !r.is_empty()).unwrap_or("HEAD");
    let tip = repo
        .rev_parse_single(spec)
        .map_err(|e| err(format!("rev-parse {spec:?}: {e}")))?;
    let walk = repo
        .rev_walk([tip.detach()])
        .sorting(gix::revision::walk::Sorting::TopoOrder)
        .all()
        .map_err(err)?;
    let tokens: Vec<String> = query
        .unwrap_or("")
        .split_whitespace()
        .map(|s| s.to_lowercase())
        .collect();
    let mut out = Vec::new();
    for info in walk {
        if out.len() >= limit {
            break;
        }
        let info = info.map_err(err)?;
        let id = info.id;
        let commit = match repo.find_commit(id) {
            Ok(c) => c,
            Err(_) => continue,
        };
        let (author, email, time, summary, full) = commit_fields(&commit);
        if !tokens.is_empty() {
            let hay = format!(
                "{} {} {} {} {}",
                id, author, email, summary, full
            )
            .to_lowercase();
            if !tokens.iter().all(|t| hay.contains(t)) {
                continue;
            }
        }
        let parents: Vec<ObjectId> = commit.parent_ids().map(|p| p.detach()).collect();
        out.push((id, parents, author, email, time, summary, full));
    }
    Ok(out)
}

/// Search commits in DIR. Returns a JSON array ordered from newest to oldest.
fn log_impl(
    dir: String,
    query: Option<String>,
    limit: Option<i64>,
    rev: Option<String>,
) -> Result<String> {
    let p = absolute(Path::new(&dir))?;
    let repo = gix::discover(&p).map_err(|e| err(format!("discover: {e}")))?;
    let limit = limit.unwrap_or(200).max(1) as usize;
    let commits = walk_commits(&repo, rev.as_deref(), limit, query.as_deref())?;
    let refs = collect_refs(&repo);
    let mut rows = Vec::new();
    for (id, parents, author, email, time, summary, full) in commits {
        let ref_names = refs.get(&id).cloned().unwrap_or_default();
        let parent_names: Vec<String> = parents.iter().map(|p| p.to_string()).collect();
        rows.push(commit_json(
            id,
            &author,
            &email,
            time,
            &summary,
            &full,
            &parent_names,
            &ref_names,
        ));
    }
    Ok(format!("[{}]", rows.join(",")))
}

#[defun]
fn log(
    dir: String,
    query: Option<String>,
    limit: Option<i64>,
    rev: Option<String>,
) -> Result<String> {
    log_impl(dir, query, limit, rev)
}

#[defun]
fn log_async(
    dir: String,
    query: Option<String>,
    limit: Option<i64>,
    rev: Option<String>,
) -> Result<i64> {
    Ok(spawn_request(move || log_impl(dir, query, limit, rev)))
}

fn assign_parent(
    lanes: &mut Vec<Option<ObjectId>>,
    parent: ObjectId,
    preferred: Option<usize>,
    segments: &mut Vec<(usize, usize, bool)>,
    c: usize,
) {
    if let Some(pos) = lanes.iter().position(|l| *l == Some(parent)) {
        if pos != c {
            segments.push((c, pos, false));
        }
        return;
    }
    let slot = preferred
        .filter(|&i| i < lanes.len() && lanes[i].is_none())
        .or_else(|| lanes.iter().position(|l| l.is_none()));
    let idx = match slot {
        Some(i) => i,
        None => {
            lanes.push(None);
            lanes.len() - 1
        }
    };
    lanes[idx] = Some(parent);
    if idx != c {
        segments.push((c, idx, false));
    }
}

fn build_graph(
    commits: Vec<(ObjectId, Vec<ObjectId>, String, String, i64, String, String)>,
    refs: &HashMap<ObjectId, Vec<String>>,
) -> Vec<(String, usize, ObjectId, String, String, i64, String, Vec<String>)> {
    let mut lanes: Vec<Option<ObjectId>> = Vec::new();
    let mut rows: Vec<(Vec<char>, usize, ObjectId, String, String, i64, String, Vec<String>)> =
        Vec::new();
    for (id, parents, author, email, time, summary, _full) in commits {
        let matching: Vec<usize> = lanes
            .iter()
            .enumerate()
            .filter_map(|(i, l)| if *l == Some(id) { Some(i) } else { None })
            .collect();
        let c = if let Some(&first) = matching.first() {
            first
        } else if let Some(i) = lanes.iter().position(|l| l.is_none()) {
            lanes[i] = Some(id);
            i
        } else {
            lanes.push(Some(id));
            lanes.len() - 1
        };
        let closing: Vec<usize> = matching.iter().copied().filter(|&i| i != c).collect();
        let was_active: Vec<bool> = lanes.iter().map(|l| l.is_some()).collect();
        let old_len = lanes.len();
        let mut cells: Vec<char> = (0..old_len)
            .map(|i| {
                if i == c {
                    '●'
                } else if lanes[i].is_some() {
                    '│'
                } else {
                    ' '
                }
            })
            .collect();
        for lane in &closing {
            lanes[*lane] = None;
        }
        lanes[c] = None;

        let mut segments: Vec<(usize, usize, bool)> = closing
            .iter()
            .map(|&j| (c, j, true))
            .collect();
        let mut first = true;
        for parent in parents {
            let preferred = if first { Some(c) } else { None };
            assign_parent(&mut lanes, parent, preferred, &mut segments, c);
            first = false;
        }
        let new_len = lanes.len().max(c + 1).max(old_len);
        cells.resize(new_len, ' ');

        for &(a, b, close) in &segments {
            if a == b {
                continue;
            }
            let (lo, hi) = if a < b { (a, b) } else { (b, a) };
            for lane in (lo + 1)..hi {
                match cells[lane] {
                    '│' => cells[lane] = '┼',
                    ' ' => cells[lane] = '─',
                    _ => {}
                }
            }
            if b > a {
                cells[b] = if close {
                    '╯'
                } else if was_active.get(b).copied().unwrap_or(false) {
                    '┤'
                } else {
                    '╮'
                };
            } else {
                cells[b] = if close {
                    '╰'
                } else if was_active.get(b).copied().unwrap_or(false) {
                    '├'
                } else {
                    '╭'
                };
            }
        }

        let mut row: Vec<char> = Vec::with_capacity(new_len * 2 - 1);
        for i in 0..new_len {
            row.push(cells[i]);
            if i + 1 < new_len {
                let mut horiz = false;
                for &(a, b, _) in &segments {
                    let (lo, hi) = if a < b { (a, b) } else { (b, a) };
                    if i >= lo && i < hi {
                        horiz = true;
                        break;
                    }
                }
                row.push(if horiz { '─' } else { ' ' });
            }
        }
        rows.push((
            row,
            c,
            id,
            author,
            email,
            time,
            summary,
            refs.get(&id).cloned().unwrap_or_default(),
        ));
        while lanes.last() == Some(&None) {
            lanes.pop();
        }
    }
    let max_cols = rows.iter().map(|(row, ..)| row.len()).max().unwrap_or(0);
    rows.into_iter()
        .map(|(mut row, c, id, author, email, time, summary, ref_names)| {
            row.resize(max_cols, ' ');
            let graph: String = row.into_iter().collect();
            (graph, c, id, author, email, time, summary, ref_names)
        })
        .collect()
}

/// Return a JSON array of graph rows for DIR up to LIMIT commits.
fn graph_impl(dir: String, limit: Option<i64>, rev: Option<String>) -> Result<String> {
    let p = absolute(Path::new(&dir))?;
    let repo = gix::discover(&p).map_err(|e| err(format!("discover: {e}")))?;
    let limit = limit.unwrap_or(300).max(1) as usize;
    let commits = walk_commits(&repo, rev.as_deref(), limit, None)?;
    let refs = collect_refs(&repo);
    let rows = build_graph(commits, &refs);
    let mut out = Vec::new();
    for (graph, lane, id, author, email, time, summary, ref_names) in rows {
        let refs_json: Vec<String> = ref_names.iter().map(|r| json_str(r)).collect();
        out.push(format!(
            "{{\"graph\":{},\"lane\":{},\"id\":{},\"short\":{},\"author\":{},\"email\":{},\"time\":{},\"summary\":{},\"refs\":[{}]}}",
            json_str(&graph),
            lane,
            json_str(&id.to_string()),
            json_str(&id.to_string()[..id.to_string().len().min(7)]),
            json_str(&author),
            json_str(&email),
            time,
            json_str(&summary),
            refs_json.join(",")
        ));
    }
    Ok(format!("[{}]", out.join(",")))
}

#[defun]
fn graph(dir: String, limit: Option<i64>, rev: Option<String>) -> Result<String> {
    graph_impl(dir, limit, rev)
}

#[defun]
fn graph_async(dir: String, limit: Option<i64>, rev: Option<String>) -> Result<i64> {
    Ok(spawn_request(move || graph_impl(dir, limit, rev)))
}
