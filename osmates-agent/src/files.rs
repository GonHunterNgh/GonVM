use std::collections::HashMap;
#[cfg(unix)]
use std::fs::Permissions;
use std::fs::{File, OpenOptions};
use std::io::Read;
#[cfg(unix)]
use std::os::unix::fs::{FileExt, MetadataExt, OpenOptionsExt, PermissionsExt};
#[cfg(unix)]
use std::os::unix::io::AsRawFd;
#[cfg(windows)]
use std::os::windows::fs::{FileExt, OpenOptionsExt};
use std::sync::{Arc, Condvar, LazyLock, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

use crate::protocol::RpcError;
#[cfg(unix)]
use crate::users::Account;

// A chunk is the bytes of one message.
pub const MAX_CHUNK: usize = 512 * 1024;
const MAX_TRANSFER_ID: usize = 64;
const HANDLE_TTL: Duration = Duration::from_secs(10);
const MAX_CACHED_HANDLES: usize = 32;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ReadParams {
    pub path: String,
    pub offset: u64,
    pub length: usize,
    #[serde(default)]
    pub transfer_id: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Chunk {
    pub eof: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WriteParams {
    pub path: String,
    pub offset: u64,
    #[serde(default)]
    pub truncate: bool,
    pub mode: Option<u32>,
    pub owner: Option<String>,
    #[serde(default)]
    pub staged: Option<bool>,
    #[serde(default)]
    pub transfer_id: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommitParams {
    pub path: String,
    #[serde(default)]
    pub staging_path: Option<String>,
    #[serde(default)]
    pub mode: Option<u32>,
    #[serde(default)]
    pub transfer_id: Option<String>,
    #[serde(default)]
    pub digest: Option<bool>,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CommitResult {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub digest: Option<Digest>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PathParams {
    pub path: String,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Stat {
    pub kind: Kind,
    pub size: u64,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    File,
    Directory,
    Symlink,
    Other,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Digest {
    pub size: u64,
    pub sha256: String,
}

// A path that is absolute for the host may not be for this system, such as C:\x in Linux or /x in Windows.
fn check(path: &str) -> Result<(), RpcError> {
    if !std::path::Path::new(path).is_absolute() {
        return Err(RpcError::invalid_params(format!(
            "\"{path}\" is not an absolute path here"
        )));
    }
    Ok(())
}

fn check_transfer_id(transfer_id: Option<&str>) -> Result<(), RpcError> {
    if let Some(id) = transfer_id {
        let valid = !id.is_empty()
            && id.len() <= MAX_TRANSFER_ID
            && id
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_');
        if !valid {
            return Err(RpcError::invalid_params(
                "transferId must be 1 to 64 ASCII letters, digits, '-' or '_'",
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
pub fn staging_path_for(path: &str) -> String {
    staging_path_with_id(path, None)
}

pub fn staging_path_with_id(path: &str, transfer_id: Option<&str>) -> String {
    let suffix = match transfer_id {
        Some(id) => format!("osmates-part.{id}"),
        None => "osmates-part".to_string(),
    };
    let path_obj = std::path::Path::new(path);
    match (path_obj.parent(), path_obj.file_name()) {
        (Some(parent), Some(name)) => parent
            .join(format!(".{}.{suffix}", name.to_string_lossy()))
            .to_string_lossy()
            .into_owned(),
        _ => format!("{path}.{suffix}"),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum HandleKind {
    Read,
    Write,
}

struct CachedHandle {
    target: String,
    file: Arc<File>,
    expires_at: Instant,
}

struct HandleState {
    entries: HashMap<(u64, String, HandleKind), CachedHandle>,
    reaper_started: bool,
}

// Keeps one open handle per active (connection, transfer_id) so chunked transfers avoid
// repeated open/close cycles and Windows Defender real-time scans on every 512 KiB chunk.
pub struct HandleCache {
    state: Mutex<HandleState>,
    changed: Condvar,
    ttl: Duration,
}

pub static HANDLES: LazyLock<HandleCache> = LazyLock::new(|| HandleCache::new(HANDLE_TTL));

impl HandleCache {
    fn new(ttl: Duration) -> Self {
        Self {
            state: Mutex::new(HandleState {
                entries: HashMap::new(),
                reaper_started: false,
            }),
            changed: Condvar::new(),
            ttl,
        }
    }

    fn get(
        &self,
        connection: u64,
        transfer_id: &str,
        kind: HandleKind,
        target: &str,
    ) -> Option<Arc<File>> {
        let now = Instant::now();
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        state.entries.retain(|_, entry| entry.expires_at > now);
        let key = (connection, transfer_id.to_string(), kind);
        if let Some(entry) = state.entries.get_mut(&key) {
            if entry.target == target {
                entry.expires_at = now + self.ttl;
                return Some(Arc::clone(&entry.file));
            }
            state.entries.remove(&key);
        }
        None
    }

    fn insert(
        &self,
        connection: u64,
        transfer_id: &str,
        kind: HandleKind,
        target: String,
        file: Arc<File>,
    ) {
        let now = Instant::now();
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        state.entries.retain(|_, entry| entry.expires_at > now);
        let key = (connection, transfer_id.to_string(), kind);
        if !state.entries.contains_key(&key)
            && state.entries.len() >= MAX_CACHED_HANDLES
            && let Some(oldest) = state
                .entries
                .iter()
                .min_by_key(|(_, entry)| entry.expires_at)
                .map(|(key, _)| key.clone())
        {
            state.entries.remove(&oldest);
        }
        state.entries.insert(
            key,
            CachedHandle {
                target,
                file,
                expires_at: now + self.ttl,
            },
        );
        if !state.reaper_started && std::ptr::eq(self, &*HANDLES) {
            state.reaper_started = true;
            let _ = thread::Builder::new()
                .name("file-handle-reaper".into())
                .spawn(|| HANDLES.reap_forever());
        }
        self.changed.notify_one();
    }

    fn evict_transfer(&self, connection: u64, transfer_id: &str) {
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        state
            .entries
            .remove(&(connection, transfer_id.to_string(), HandleKind::Read));
        state
            .entries
            .remove(&(connection, transfer_id.to_string(), HandleKind::Write));
    }

    fn evict_target(&self, connection: u64, target: &str) {
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        state
            .entries
            .retain(|(conn, _, _), entry| *conn != connection || entry.target != target);
    }

    pub fn close_connection(&self, connection: u64) {
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        state.entries.retain(|(conn, _, _), _| *conn != connection);
    }

    fn reap_forever(&self) {
        let mut state = self
            .state
            .lock()
            .expect("the file handle cache lock is never poisoned");
        loop {
            let now = Instant::now();
            state.entries.retain(|_, entry| entry.expires_at > now);
            let next = state.entries.values().map(|entry| entry.expires_at).min();
            match next {
                None => {
                    state = self
                        .changed
                        .wait(state)
                        .expect("the file handle cache lock is never poisoned");
                }
                Some(until) => {
                    let wait = until.saturating_duration_since(Instant::now());
                    if !wait.is_zero() {
                        state = self
                            .changed
                            .wait_timeout(state, wait)
                            .expect("the file handle cache lock is never poisoned")
                            .0;
                    }
                }
            }
        }
    }
}

#[cfg(windows)]
fn open_options() -> OpenOptions {
    use windows_sys::Win32::Storage::FileSystem::{
        FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
    };
    let mut options = OpenOptions::new();
    options.share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE);
    options
}

#[cfg(not(windows))]
fn open_options() -> OpenOptions {
    OpenOptions::new()
}

// The chunk's bytes go with the answer.
#[cfg(test)]
pub fn read(params: ReadParams) -> Result<(Chunk, Vec<u8>), RpcError> {
    read_on(0, params)
}

pub fn read_on(connection: u64, params: ReadParams) -> Result<(Chunk, Vec<u8>), RpcError> {
    check(&params.path)?;
    check_transfer_id(params.transfer_id.as_deref())?;
    if params.length > MAX_CHUNK {
        return Err(RpcError::invalid_params(format!(
            "length must be at most {MAX_CHUNK}"
        )));
    }
    let file = if let Some(transfer_id) = params.transfer_id.as_deref() {
        match HANDLES.get(connection, transfer_id, HandleKind::Read, &params.path) {
            Some(file) => file,
            None => {
                let opened = Arc::new(
                    open_options()
                        .read(true)
                        .open(&params.path)
                        .map_err(|error| {
                            RpcError::system(&format!("cannot open {}", params.path), &error)
                        })?,
                );
                HANDLES.insert(
                    connection,
                    transfer_id,
                    HandleKind::Read,
                    params.path.clone(),
                    Arc::clone(&opened),
                );
                opened
            }
        }
    } else {
        Arc::new(
            open_options()
                .read(true)
                .open(&params.path)
                .map_err(|error| {
                    RpcError::system(&format!("cannot open {}", params.path), &error)
                })?,
        )
    };
    let mut data = vec![0u8; params.length];
    let mut filled = 0;
    while filled < data.len() {
        match read_at_again(&file, &mut data[filled..], params.offset + filled as u64) {
            Ok(0) => break,
            Ok(count) => filled += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => {
                return Err(RpcError::system(
                    &format!("cannot read {}", params.path),
                    &error,
                ));
            }
        }
    }
    data.truncate(filled);
    let eof = filled < params.length || params.length == 0;
    Ok((Chunk { eof }, data))
}

#[cfg(test)]
pub fn write(params: WriteParams, data: &[u8]) -> Result<(), RpcError> {
    write_on(0, params, data)
}

pub fn write_on(connection: u64, params: WriteParams, data: &[u8]) -> Result<(), RpcError> {
    check(&params.path)?;
    check_transfer_id(params.transfer_id.as_deref())?;
    if data.len() > MAX_CHUNK {
        return Err(RpcError::invalid_params(format!(
            "data must be at most {MAX_CHUNK} bytes"
        )));
    }
    let target = if params.staged.unwrap_or(false) {
        staging_path_with_id(&params.path, params.transfer_id.as_deref())
    } else {
        params.path.clone()
    };
    let file = if params.truncate {
        if params.mode.is_some_and(|mode| mode > 0o7777) {
            return Err(RpcError::invalid_params("mode must be at most 0o7777"));
        }
        if let Some(transfer_id) = params.transfer_id.as_deref() {
            HANDLES.evict_transfer(connection, transfer_id);
        }
        HANDLES.evict_target(connection, &target);
        let created = Arc::new(create(&params, &target)?);
        if let Some(transfer_id) = params.transfer_id.as_deref() {
            HANDLES.insert(
                connection,
                transfer_id,
                HandleKind::Write,
                target.clone(),
                Arc::clone(&created),
            );
        }
        created
    } else if let Some(transfer_id) = params.transfer_id.as_deref() {
        match HANDLES.get(connection, transfer_id, HandleKind::Write, &target) {
            Some(file) => file,
            None => {
                let opened = Arc::new(open_write(&params, &target)?);
                HANDLES.insert(
                    connection,
                    transfer_id,
                    HandleKind::Write,
                    target.clone(),
                    Arc::clone(&opened),
                );
                opened
            }
        }
    } else {
        Arc::new(open_write(&params, &target)?)
    };
    write_all_at(&file, data, params.offset).map_err(|error| failure(&target, "write", error))
}

fn open_write(
    #[cfg_attr(windows, allow(unused_variables))] params: &WriteParams,
    target: &str,
) -> Result<File, RpcError> {
    let mut opts = open_options();
    opts.write(true);
    #[cfg(unix)]
    if params.staged.unwrap_or(false) {
        opts.custom_flags(libc::O_NOFOLLOW);
    }
    opts.open(target)
        .map_err(|error| failure(target, "open", error))
}

fn refers_to_same_file(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    #[cfg(unix)]
    if let Ok(meta_a) = std::fs::symlink_metadata(a) {
        if let Ok(meta_b) = std::fs::symlink_metadata(b)
            && meta_a.dev() == meta_b.dev()
            && meta_a.ino() == meta_b.ino()
        {
            return true;
        }
        if let Ok(meta_b) = std::fs::metadata(b)
            && meta_a.dev() == meta_b.dev()
            && meta_a.ino() == meta_b.ino()
        {
            return true;
        }
    }
    if let (Ok(canon_a), Ok(canon_b)) = (std::fs::canonicalize(a), std::fs::canonicalize(b))
        && canon_a == canon_b
    {
        return true;
    }
    false
}

#[cfg(test)]
pub fn commit(params: CommitParams) -> Result<CommitResult, RpcError> {
    commit_on(0, params)
}

pub fn commit_on(connection: u64, params: CommitParams) -> Result<CommitResult, RpcError> {
    check(&params.path)?;
    check_transfer_id(params.transfer_id.as_deref())?;
    let staging = params
        .staging_path
        .unwrap_or_else(|| staging_path_with_id(&params.path, params.transfer_id.as_deref()));
    check(&staging)?;
    if refers_to_same_file(&staging, &params.path) {
        return Err(RpcError::invalid_params(
            "stagingPath must differ from path",
        ));
    }
    if params.mode.is_some_and(|mode| mode > 0o7777) {
        return Err(RpcError::invalid_params("mode must be at most 0o7777"));
    }
    // Release any cached handles before hashing and atomic rename (required on Windows).
    if let Some(transfer_id) = params.transfer_id.as_deref() {
        HANDLES.evict_transfer(connection, transfer_id);
    }
    HANDLES.evict_target(connection, &staging);
    HANDLES.evict_target(connection, &params.path);
    let wants_digest = params.digest.unwrap_or(false);
    let digest: Option<Digest>;
    #[cfg(unix)]
    {
        let staging_file = open_options()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&staging)
            .map_err(|error| {
                if error.raw_os_error() == Some(libc::ELOOP) {
                    RpcError::invalid_params("stagingPath must name a regular file")
                } else {
                    failure(&staging, "read", error)
                }
            })?;
        let staging_meta = staging_file
            .metadata()
            .map_err(|error| failure(&staging, "read", error))?;
        if !staging_meta.file_type().is_file() {
            return Err(RpcError::invalid_params(
                "stagingPath must name a regular file",
            ));
        }
        let effective_mode = params.mode.or_else(|| {
            std::fs::symlink_metadata(&params.path)
                .ok()
                .filter(|metadata| metadata.file_type().is_file())
                .map(|metadata| metadata.permissions().mode() & 0o7777)
        });
        if let Some(mode) = effective_mode
            && let Err(error) = staging_file.set_permissions(Permissions::from_mode(mode))
        {
            drop(staging_file);
            let _ = std::fs::remove_file(&staging);
            return Err(failure(&staging, "set the permissions of", error));
        }
        digest = if wants_digest {
            Some(hash_file(&staging_file, &staging)?)
        } else {
            None
        };
        drop(staging_file);
    }
    #[cfg(windows)]
    {
        let staging_meta = std::fs::symlink_metadata(&staging)
            .map_err(|error| failure(&staging, "read", error))?;
        if !staging_meta.file_type().is_file() {
            return Err(RpcError::invalid_params(
                "stagingPath must name a regular file",
            ));
        }
        digest = if wants_digest {
            let file = open_options()
                .read(true)
                .open(&staging)
                .map_err(|error| failure(&staging, "open", error))?;
            Some(hash_file(&file, &staging)?)
        } else {
            None
        };
    }
    if let Err(error) = replace_file(&staging, &params.path) {
        let _ = std::fs::remove_file(&staging);
        return Err(RpcError::system(
            &format!("cannot commit {staging} to {}", params.path),
            &error,
        ));
    }
    Ok(CommitResult { digest })
}

// Follows symbolic links, so only one that leads nowhere is described as a link.
pub fn stat(params: PathParams) -> Result<Stat, RpcError> {
    describe(&params.path)
}

fn describe(path: &str) -> Result<Stat, RpcError> {
    check(path)?;
    let metadata = match std::fs::metadata(path) {
        Ok(metadata) => metadata,
        Err(error) => match std::fs::symlink_metadata(path) {
            Ok(link) if link.is_symlink() => {
                return Ok(Stat {
                    kind: Kind::Symlink,
                    size: link.len(),
                });
            }
            _ => return Err(RpcError::system(&format!("cannot read {path}"), &error)),
        },
    };
    let kind = if metadata.is_file() {
        Kind::File
    } else if metadata.is_dir() {
        Kind::Directory
    } else {
        Kind::Other
    };
    Ok(Stat {
        kind,
        size: metadata.len(),
    })
}

pub fn digest(params: PathParams) -> Result<Digest, RpcError> {
    let path = params.path;
    // Opening a FIFO would wait for a writer.
    if describe(&path)?.kind != Kind::File {
        return Err(RpcError::invalid_params(format!(
            "{path} is not a regular file"
        )));
    }
    let file = open_options()
        .read(true)
        .open(&path)
        .map_err(|error| failure(&path, "open", error))?;
    hash_file(&file, &path)
}

fn hash_file(file: &File, path: &str) -> Result<Digest, RpcError> {
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 64 * 1024];
    let mut size = 0u64;
    loop {
        match read_at_again(file, &mut buffer, size) {
            Ok(0) => break,
            Ok(count) => {
                hasher.update(&buffer[..count]);
                size += count as u64;
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(failure(path, "read", error)),
        }
    }
    let sha256 = hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    Ok(Digest { size, sha256 })
}

fn failure(path: &str, action: &str, error: std::io::Error) -> RpcError {
    RpcError::system(&format!("cannot {action} {path}"), &error)
}

#[cfg(unix)]
fn replace_file(staging: &str, target: &str) -> std::io::Result<()> {
    std::fs::rename(staging, target)
}

#[cfg(windows)]
fn replace_file(staging: &str, target: &str) -> std::io::Result<()> {
    use windows_sys::Win32::Storage::FileSystem::{
        MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH, MoveFileExW,
    };
    let from = crate::service::wide(staging);
    let to = crate::service::wide(target);
    // SAFETY: both paths end with a NUL.
    if unsafe {
        MoveFileExW(
            from.as_ptr(),
            to.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

// A file's first chunk creates or empties it, with the mode and owner the request gives.
#[cfg(unix)]
fn create(params: &WriteParams, target: &str) -> Result<File, RpcError> {
    let owner = match &params.owner {
        Some(name) => Some(
            Account::named(name)
                .map_err(|error| RpcError::system("cannot read the account database", &error))?
                .ok_or_else(|| RpcError::invalid_params(format!("there is no user \"{name}\"")))?,
        ),
        None => None,
    };
    let inherited_owner = if params.staged.unwrap_or(false) && params.owner.is_none() {
        std::fs::symlink_metadata(&params.path)
            .ok()
            .filter(|metadata| metadata.file_type().is_file())
            .map(|metadata| (metadata.uid(), metadata.gid()))
    } else {
        None
    };
    let mode = params.mode.unwrap_or(0o644);
    let file = if params.staged.unwrap_or(false) {
        // Unlink any pre-existing symlink or stale staging file without touching its target, then open O_CREAT|O_EXCL.
        let _ = std::fs::remove_file(target);
        open_options()
            .write(true)
            .create_new(true)
            .mode(mode)
            .open(target)
            .map_err(|error| failure(target, "create", error))?
    } else {
        open_options()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(mode)
            .open(target)
            .map_err(|error| failure(target, "create", error))?
    };
    // The create mode is reduced by the umask, and an existing file keeps its own mode.
    file.set_permissions(Permissions::from_mode(mode))
        .map_err(|error| failure(target, "set the permissions of", error))?;
    if let Some(owner) = owner {
        // SAFETY: the descriptor belongs to `file`, which is open.
        if unsafe { libc::fchown(file.as_raw_fd(), owner.uid, owner.gid) } != 0 {
            return Err(failure(
                target,
                "change the owner of",
                std::io::Error::last_os_error(),
            ));
        }
    } else if let Some((uid, gid)) = inherited_owner {
        // Preserve the existing target's UID/GID when replacing via a new staged inode without an explicit `owner`.
        // SAFETY: `geteuid`/`getegid` take no pointers; `file` is open.
        if (uid, gid) != unsafe { (libc::geteuid(), libc::getegid()) }
            && unsafe { libc::fchown(file.as_raw_fd(), uid, gid) } != 0
        {
            let error = std::io::Error::last_os_error();
            drop(file);
            let _ = std::fs::remove_file(target);
            return Err(failure(target, "preserve the owner of", error));
        }
    }
    Ok(file)
}

// Windows files have no POSIX mode, so the request's goes unused, and their owners are not POSIX accounts.
#[cfg(windows)]
fn create(params: &WriteParams, target: &str) -> Result<File, RpcError> {
    if params.owner.is_some() {
        return Err(RpcError::invalid_params(
            "files in Windows guests have no POSIX owner",
        ));
    }
    open_options()
        .write(true)
        .create(true)
        .truncate(true)
        .open(target)
        .map_err(|error| failure(target, "create", error))
}

#[cfg(unix)]
fn read_at(file: &File, buffer: &mut [u8], offset: u64) -> std::io::Result<usize> {
    file.read_at(buffer, offset)
}

#[cfg(windows)]
fn read_at(file: &File, buffer: &mut [u8], offset: u64) -> std::io::Result<usize> {
    file.seek_read(buffer, offset)
}

// viofs fails a read it hands over from its completion DPC with this, and the same read again works (ADR-0062).
#[cfg(windows)]
fn failed_page_in(error: &std::io::Error) -> bool {
    error.raw_os_error() == Some(windows_sys::Win32::Foundation::ERROR_SWAPERROR as i32)
}

#[cfg(not(windows))]
fn failed_page_in(_: &std::io::Error) -> bool {
    false
}

const READS: usize = 3;

fn again(
    mut read: impl FnMut() -> std::io::Result<usize>,
    transient: impl Fn(&std::io::Error) -> bool,
) -> std::io::Result<usize> {
    let mut reads = 1;
    loop {
        match read() {
            Err(error) if reads < READS && transient(&error) => reads += 1,
            result => return result,
        }
    }
}

fn read_at_again(file: &File, buffer: &mut [u8], offset: u64) -> std::io::Result<usize> {
    again(|| read_at(file, buffer, offset), failed_page_in)
}

// Reads at its own offset rather than the file's position, so a read that failed leaves nothing to undo.
#[cfg_attr(not(windows), allow(dead_code))]
pub struct Reading {
    file: File,
    offset: u64,
}

#[cfg_attr(not(windows), allow(dead_code))]
impl Reading {
    pub fn new(file: File) -> Self {
        Self { file, offset: 0 }
    }
}

impl Read for Reading {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        let count = read_at_again(&self.file, buffer, self.offset)?;
        self.offset += count as u64;
        Ok(count)
    }
}

#[cfg(unix)]
fn write_all_at(file: &File, data: &[u8], offset: u64) -> std::io::Result<()> {
    file.write_all_at(data, offset)
}

#[cfg(windows)]
fn write_all_at(file: &File, mut data: &[u8], mut offset: u64) -> std::io::Result<()> {
    while !data.is_empty() {
        match file.seek_write(data, offset) {
            Ok(0) => return Err(std::io::ErrorKind::WriteZero.into()),
            Ok(count) => {
                data = &data[count..];
                offset += count as u64;
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error),
        }
    }
    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::MetadataExt;

    fn scratch(name: &str) -> String {
        let directory = std::env::temp_dir().join(format!("osmates-agent-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        directory.join(name).to_string_lossy().into_owned()
    }

    fn write_chunk(
        path: &str,
        offset: u64,
        data: &[u8],
        truncate: bool,
        mode: Option<u32>,
    ) -> Result<(), RpcError> {
        write(
            WriteParams {
                path: path.into(),
                offset,
                truncate,
                mode,
                owner: None,
                staged: None,
                transfer_id: None,
            },
            data,
        )
    }

    fn read_chunk(path: &str, offset: u64, length: usize) -> (Vec<u8>, bool) {
        let (chunk, data) = read(ReadParams {
            path: path.into(),
            offset,
            length,
            transfer_id: None,
        })
        .unwrap();
        (data, chunk.eof)
    }

    #[test]
    fn writes_and_reads_a_file_in_chunks() {
        let path = scratch("chunks");
        write_chunk(&path, 0, b"hello ", true, Some(0o600)).unwrap();
        write_chunk(&path, 6, b"world", false, None).unwrap();
        assert_eq!(std::fs::metadata(&path).unwrap().mode() & 0o7777, 0o600);

        assert_eq!(read_chunk(&path, 0, 6), (b"hello ".to_vec(), false));
        assert_eq!(read_chunk(&path, 6, 6), (b"world".to_vec(), true));
        assert_eq!(read_chunk(&path, 20, 6), (Vec::new(), true));
    }

    #[test]
    fn truncating_replaces_the_contents_and_sets_the_mode() {
        let path = scratch("replaced");
        write_chunk(&path, 0, b"a long first version", true, Some(0o600)).unwrap();
        write_chunk(&path, 0, b"short", true, Some(0o755)).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"short");
        assert_eq!(std::fs::metadata(&path).unwrap().mode() & 0o7777, 0o755);
    }

    #[test]
    fn refuses_paths_this_system_takes_as_relative() {
        for path in ["relative/file", "C:\\Users\\Public\\file"] {
            let error = write_chunk(path, 0, b"x", true, None).unwrap_err();
            assert_eq!(error.code, RpcError::INVALID_PARAMS);
            let error = read(ReadParams {
                path: path.into(),
                offset: 0,
                length: 1,
                transfer_id: None,
            })
            .unwrap_err();
            assert_eq!(error.code, RpcError::INVALID_PARAMS);
        }
    }

    #[test]
    fn a_later_chunk_needs_the_file() {
        let error = write_chunk(&scratch("missing"), 4, b"x", false, None).unwrap_err();
        assert_eq!(error.code, RpcError::SYSTEM_ERROR);
        assert_eq!(error.data.unwrap()["errno"], libc::ENOENT);
    }

    #[test]
    fn describes_files_directories_and_dangling_links() {
        let path = scratch("described");
        write_chunk(&path, 0, b"twelve bytes", true, None).unwrap();
        let link = scratch("dangling");
        let _ = std::fs::remove_file(&link);
        std::os::unix::fs::symlink(scratch("nowhere"), &link).unwrap();
        let stat = |path: &str| stat(PathParams { path: path.into() });

        assert_eq!(
            stat(&path).unwrap(),
            Stat {
                kind: Kind::File,
                size: 12
            }
        );
        assert_eq!(stat("/").unwrap().kind, Kind::Directory);
        assert_eq!(stat("/dev/null").unwrap().kind, Kind::Other);
        assert_eq!(stat(&link).unwrap().kind, Kind::Symlink);
        let error = stat(&scratch("nowhere")).unwrap_err();
        assert_eq!(error.code, RpcError::SYSTEM_ERROR);
        assert_eq!(error.data.unwrap()["errno"], libc::ENOENT);
    }

    #[test]
    fn digests_a_regular_file() {
        let path = scratch("digested");
        write_chunk(&path, 0, b"abc", true, None).unwrap();
        let digest = |path: &str| digest(PathParams { path: path.into() });
        assert_eq!(
            digest(&path).unwrap(),
            Digest {
                size: 3,
                sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into()
            }
        );
        assert_eq!(digest("/").unwrap_err().code, RpcError::INVALID_PARAMS);
        assert_eq!(
            digest(&scratch("absent")).unwrap_err().code,
            RpcError::SYSTEM_ERROR
        );
    }

    #[test]
    fn refuses_oversized_chunks_and_bad_modes() {
        let path = scratch("limits");
        let error = read(ReadParams {
            path: path.clone(),
            offset: 0,
            length: MAX_CHUNK + 1,
            transfer_id: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
        let error = write_chunk(&path, 0, &vec![0; MAX_CHUNK + 1], true, None).unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
        let error = write_chunk(&path, 0, b"x", true, Some(0o10000)).unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
    }

    #[test]
    fn staged_writes_and_commits_atomically_with_out_of_order_chunks() {
        let target = scratch("staged_target");
        let staging = staging_path_for(&target);
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&staging);

        write_chunk(&target, 0, b"old-contents", true, Some(0o600)).unwrap();

        // Start staged file (truncated empty) then write chunks out of order: chunk 2, chunk 1, chunk 0.
        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"",
        )
        .unwrap();
        write(
            WriteParams {
                path: target.clone(),
                offset: 12,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"end!",
        )
        .unwrap();
        write(
            WriteParams {
                path: target.clone(),
                offset: 6,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"world-",
        )
        .unwrap();
        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"hello-",
        )
        .unwrap();

        // Target remains untouched until commit.
        assert_eq!(std::fs::read(&target).unwrap(), b"old-contents");
        assert!(std::path::Path::new(&staging).exists());

        assert_eq!(
            commit(CommitParams {
                path: target.clone(),
                staging_path: None,
                mode: Some(0o755),
                transfer_id: None,
                digest: None,
            })
            .unwrap(),
            CommitResult { digest: None }
        );

        assert_eq!(std::fs::read(&target).unwrap(), b"hello-world-end!");
        assert_eq!(std::fs::metadata(&target).unwrap().mode() & 0o7777, 0o755);
        assert!(!std::path::Path::new(&staging).exists());

        let expected_hash = {
            let mut hasher = Sha256::new();
            hasher.update(b"hello-world-end!");
            hasher
                .finalize()
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect::<String>()
        };
        assert_eq!(
            digest(PathParams { path: target }).unwrap(),
            Digest {
                size: 16,
                sha256: expected_hash,
            }
        );
    }

    #[test]
    fn commit_with_explicit_staging_path_replaces_target() {
        let target = scratch("explicit_target");
        let staging = scratch(".explicit_target.1234.osmates-tmp");
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&staging);

        write_chunk(&target, 0, b"before", true, Some(0o600)).unwrap();
        write_chunk(&staging, 0, b"", true, None).unwrap();
        write_chunk(&staging, 5, b"after", false, None).unwrap();
        write_chunk(&staging, 0, b"new--", false, None).unwrap();

        assert_eq!(std::fs::read(&target).unwrap(), b"before");

        commit(CommitParams {
            path: target.clone(),
            staging_path: Some(staging.clone()),
            mode: Some(0o640),
            transfer_id: None,
            digest: None,
        })
        .unwrap();

        assert_eq!(std::fs::read(&target).unwrap(), b"new--after");
        assert_eq!(std::fs::metadata(&target).unwrap().mode() & 0o7777, 0o640);
        assert!(!std::path::Path::new(&staging).exists());
    }

    #[test]
    fn commit_cleans_up_staging_file_on_failure() {
        let dir_target = scratch("commit_dir_target");
        std::fs::create_dir_all(&dir_target).unwrap();
        let staging = scratch(".commit_dir_target.osmates-tmp");
        write_chunk(&staging, 0, b"payload", true, None).unwrap();

        let error = commit(CommitParams {
            path: dir_target.clone(),
            staging_path: Some(staging.clone()),
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::SYSTEM_ERROR);
        assert!(!std::path::Path::new(&staging).exists());
        let _ = std::fs::remove_dir(&dir_target);
    }

    #[test]
    fn commit_refuses_invalid_or_relative_paths() {
        let valid_staging = scratch(".valid_stage_untouched");
        write_chunk(&valid_staging, 0, b"keep", true, None).unwrap();

        for bad in ["relative/file", "C:\\Users\\Public\\file"] {
            let error = commit(CommitParams {
                path: bad.into(),
                staging_path: Some(valid_staging.clone()),
                mode: None,
                transfer_id: None,
                digest: None,
            })
            .unwrap_err();
            assert_eq!(error.code, RpcError::INVALID_PARAMS);
            // Invalid params must not remove the staging file.
            assert!(std::path::Path::new(&valid_staging).exists());

            let error = commit(CommitParams {
                path: scratch("valid_target"),
                staging_path: Some(bad.into()),
                mode: None,
                transfer_id: None,
                digest: None,
            })
            .unwrap_err();
            assert_eq!(error.code, RpcError::INVALID_PARAMS);
        }

        let same = scratch("same_path");
        let error = commit(CommitParams {
            path: same.clone(),
            staging_path: Some(same),
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);

        let error = commit(CommitParams {
            path: scratch("bad_mode_target"),
            staging_path: Some(valid_staging.clone()),
            mode: Some(0o10000),
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
        let _ = std::fs::remove_file(&valid_staging);
    }
}

#[cfg(test)]
mod reading {
    use super::*;
    use std::io::{Seek, SeekFrom};

    fn page_in() -> std::io::Error {
        std::io::Error::other("page-in")
    }

    #[test]
    fn reads_again_after_a_failed_page_in() {
        let mut calls = 0;
        let result = again(
            || {
                calls += 1;
                if calls < 3 { Err(page_in()) } else { Ok(7) }
            },
            |_| true,
        );
        assert_eq!(result.unwrap(), 7);
        assert_eq!(calls, 3);
    }

    #[test]
    fn stops_after_three_reads() {
        let mut calls = 0;
        let result = again(
            || {
                calls += 1;
                Err(page_in())
            },
            |_| true,
        );
        assert_eq!(result.unwrap_err().to_string(), "page-in");
        assert_eq!(calls, 3);
    }

    #[test]
    fn does_not_read_again_after_another_error() {
        let mut calls = 0;
        let result = again(
            || {
                calls += 1;
                Err(page_in())
            },
            |_| false,
        );
        assert!(result.is_err());
        assert_eq!(calls, 1);
    }

    #[test]
    fn reads_on_from_its_own_offset() {
        let path =
            std::env::temp_dir().join(format!("osmates-agent-reading-{}", std::process::id()));
        let contents: Vec<u8> = (0..(1 << 20) + 3)
            .map(|index| (index % 251) as u8)
            .collect();
        std::fs::write(&path, &contents).unwrap();
        let mut file = File::open(&path).unwrap();
        file.seek(SeekFrom::End(0)).unwrap();
        let mut reading = Reading::new(file);
        let mut read = Vec::new();
        reading
            .by_ref()
            .take(1 << 20)
            .read_to_end(&mut read)
            .unwrap();
        std::io::copy(&mut reading, &mut read).unwrap();
        std::fs::remove_file(&path).unwrap();
        assert_eq!(read, contents);
    }
}

#[cfg(test)]
mod staging_tests {
    use super::*;

    fn temp_path(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("osmates-agent-stage-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir.join(name).to_string_lossy().into_owned()
    }

    #[test]
    fn staged_multi_chunk_commit_replaces_existing_target_on_any_platform() {
        let target = temp_path("app.bin");
        let staging = staging_path_for(&target);
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&staging);

        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: None,
                transfer_id: None,
            },
            b"initial",
        )
        .unwrap();

        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"",
        )
        .unwrap();
        write(
            WriteParams {
                path: target.clone(),
                offset: 4,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"two!",
        )
        .unwrap();
        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"one-",
        )
        .unwrap();

        assert_eq!(std::fs::read(&target).unwrap(), b"initial");

        commit(CommitParams {
            path: target.clone(),
            staging_path: None,
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap();

        assert_eq!(std::fs::read(&target).unwrap(), b"one-two!");
        assert!(!std::path::Path::new(&staging).exists());
        let _ = std::fs::remove_file(&target);
    }

    #[test]
    fn commit_rejects_relative_paths_on_any_platform() {
        let error = commit(CommitParams {
            path: "relative/target.bin".into(),
            staging_path: Some(temp_path("stage.bin")),
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);

        let error = commit(CommitParams {
            path: temp_path("target.bin"),
            staging_path: Some("relative/stage.bin".into()),
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
    }

    #[test]
    fn read_zero_length_reports_eof() {
        let target = temp_path("zero-read.bin");
        let _ = std::fs::remove_file(&target);
        std::fs::write(&target, b"hello").unwrap();

        let (chunk, data) = read(ReadParams {
            path: target.clone(),
            offset: 0,
            length: 0,
            transfer_id: None,
        })
        .unwrap();
        assert!(chunk.eof);
        assert!(data.is_empty());
        let _ = std::fs::remove_file(&target);
    }

    #[test]
    fn transfer_id_isolates_concurrent_staging_caches_handle_and_returns_commit_digest() {
        let target = temp_path("concurrent.bin");
        let stage_a = staging_path_with_id(&target, Some("tx-a"));
        let stage_b = staging_path_with_id(&target, Some("tx-b"));
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&stage_a);
        let _ = std::fs::remove_file(&stage_b);

        assert_ne!(stage_a, stage_b);
        assert!(stage_a.ends_with(".concurrent.bin.osmates-part.tx-a"));

        // Interleave two concurrent staged writes to the same target under distinct transfer IDs.
        write_on(
            1,
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: Some("tx-a".into()),
            },
            b"aaaa-",
        )
        .unwrap();
        write_on(
            2,
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: Some("tx-b".into()),
            },
            b"bbbb-",
        )
        .unwrap();
        write_on(
            1,
            WriteParams {
                path: target.clone(),
                offset: 5,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: Some("tx-a".into()),
            },
            b"1111",
        )
        .unwrap();
        write_on(
            2,
            WriteParams {
                path: target.clone(),
                offset: 5,
                truncate: false,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: Some("tx-b".into()),
            },
            b"2222",
        )
        .unwrap();

        assert!(
            HANDLES
                .get(1, "tx-a", HandleKind::Write, &stage_a)
                .is_some()
        );
        assert!(
            HANDLES
                .get(2, "tx-b", HandleKind::Write, &stage_b)
                .is_some()
        );

        let committed_a = commit_on(
            1,
            CommitParams {
                path: target.clone(),
                staging_path: None,
                mode: None,
                transfer_id: Some("tx-a".into()),
                digest: Some(true),
            },
        )
        .unwrap();
        let expected_a = digest(PathParams {
            path: target.clone(),
        })
        .unwrap();
        assert_eq!(committed_a.digest, Some(expected_a));
        assert_eq!(std::fs::read(&target).unwrap(), b"aaaa-1111");
        assert!(
            HANDLES
                .get(1, "tx-a", HandleKind::Write, &stage_a)
                .is_none(),
            "commit must evict cached write handle"
        );
        // Transfer B's staging file is completely intact.
        assert_eq!(std::fs::read(&stage_b).unwrap(), b"bbbb-2222");

        let committed_b = commit_on(
            2,
            CommitParams {
                path: target.clone(),
                staging_path: None,
                mode: None,
                transfer_id: Some("tx-b".into()),
                digest: Some(true),
            },
        )
        .unwrap();
        let expected_b = digest(PathParams {
            path: target.clone(),
        })
        .unwrap();
        assert_eq!(committed_b.digest, Some(expected_b));
        assert_eq!(std::fs::read(&target).unwrap(), b"bbbb-2222");

        // Chunked reads with transferId reuse cached read handle and clean up on connection close.
        let (chunk1, data1) = read_on(
            9,
            ReadParams {
                path: target.clone(),
                offset: 0,
                length: 5,
                transfer_id: Some("rx-1".into()),
            },
        )
        .unwrap();
        assert!(!chunk1.eof && data1 == b"bbbb-");
        assert!(HANDLES.get(9, "rx-1", HandleKind::Read, &target).is_some());
        let (chunk2, data2) = read_on(
            9,
            ReadParams {
                path: target.clone(),
                offset: 5,
                length: 10,
                transfer_id: Some("rx-1".into()),
            },
        )
        .unwrap();
        assert!(chunk2.eof && data2 == b"2222");
        HANDLES.close_connection(9);
        assert!(HANDLES.get(9, "rx-1", HandleKind::Read, &target).is_none());

        // Reject unsafe transfer IDs (path traversal / empty / too long).
        for bad in ["", "../escape", "a/b", "a\\b", "has space"] {
            let err = write_on(
                1,
                WriteParams {
                    path: target.clone(),
                    offset: 0,
                    truncate: true,
                    mode: None,
                    owner: None,
                    staged: Some(true),
                    transfer_id: Some(bad.into()),
                },
                b"x",
            )
            .unwrap_err();
            assert_eq!(err.code, RpcError::INVALID_PARAMS, "{bad:?}");
        }
        let _ = std::fs::remove_file(&target);
    }

    #[cfg(unix)]
    #[test]
    fn commit_without_mode_preserves_existing_target_permissions() {
        use std::os::unix::fs::PermissionsExt;

        let target = temp_path("secret.conf");
        let staging = staging_path_for(&target);
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&staging);

        std::fs::write(&target, b"old").unwrap();
        std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o600)).unwrap();

        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"new-secret",
        )
        .unwrap();
        commit(CommitParams {
            path: target.clone(),
            staging_path: None,
            mode: None,
            transfer_id: None,
            digest: None,
        })
        .unwrap();

        let mode = std::fs::metadata(&target).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode, 0o600);
        assert_eq!(std::fs::read(&target).unwrap(), b"new-secret");
        let _ = std::fs::remove_file(&target);
    }

    #[cfg(unix)]
    #[test]
    fn commit_rejects_aliased_same_file_without_modifying_target() {
        use std::os::unix::fs::PermissionsExt;

        let target = temp_path("alias-target.bin");
        let _ = std::fs::remove_file(&target);
        std::fs::write(&target, b"keep-me").unwrap();
        std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o644)).unwrap();

        let parent = std::path::Path::new(&target).parent().unwrap();
        let name = std::path::Path::new(&target)
            .file_name()
            .unwrap()
            .to_str()
            .unwrap();
        let aliased = format!("{}/./{name}", parent.display());

        let error = commit(CommitParams {
            path: target.clone(),
            staging_path: Some(aliased),
            mode: Some(0o600),
            transfer_id: None,
            digest: None,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::INVALID_PARAMS);
        assert_eq!(std::fs::read(&target).unwrap(), b"keep-me");
        let mode = std::fs::metadata(&target).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode, 0o644);
        let _ = std::fs::remove_file(&target);
    }

    #[cfg(unix)]
    #[test]
    fn staged_write_unlinks_preexisting_symlink_without_touching_target() {
        let target = temp_path("symlink-target.bin");
        let staging = staging_path_for(&target);
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_file(&staging);
        std::fs::write(&target, b"untouched").unwrap();
        std::os::unix::fs::symlink(&target, &staging).unwrap();

        write(
            WriteParams {
                path: target.clone(),
                offset: 0,
                truncate: true,
                mode: None,
                owner: None,
                staged: Some(true),
                transfer_id: None,
            },
            b"staged-bytes",
        )
        .unwrap();

        assert_eq!(std::fs::read(&target).unwrap(), b"untouched");
        assert!(
            !std::fs::symlink_metadata(&staging)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        let _ = std::fs::remove_file(&staging);
        let _ = std::fs::remove_file(&target);
    }
}
