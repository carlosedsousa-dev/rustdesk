//! Root commands and the files of the user who runs them. macOS `sudo` and Linux `sudo -E` keep the
//! caller's HOME, so a command stores its config and log there, and RustDesk, running as the user,
//! can neither read a config of root's nor write to a directory of root's.

use hbb_common::{
    config::{Config, Config2},
    libc,
};
use std::{
    ffi::CString,
    fs::{read_dir, File, Metadata},
    io::{stderr, Error, Result, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{fchown, MetadataExt},
        io::{AsRawFd, FromRawFd},
    },
    path::{Component, Path},
};

/// Gives the config and log directories in the home, which this root process may have stored to,
/// back to the owner of the home when the process exits: some commands do not return.
pub fn give_back_at_exit() {
    extern "C" fn at_exit() {
        give_back();
    }
    unsafe { libc::atexit(at_exit) };
}

/// The same at once.
pub fn give_back() {
    if unsafe { libc::geteuid() } != 0 {
        return;
    }
    let home_path = Config::get_home();
    let Ok(home) = File::open(&home_path) else {
        return;
    };
    let owner = match home.metadata() {
        Ok(owner) if owner.uid() != 0 => owner,
        _ => return,
    };
    let logs = Config::log_path();
    let mut paths = vec![Config::file(), Config2::file(), logs.clone()];
    // Each command and process logs to a directory of its own.
    paths.extend(
        read_dir(logs)
            .into_iter()
            .flatten()
            .flatten()
            .map(|x| x.path()),
    );
    for path in paths {
        let Ok(in_home) = path.strip_prefix(&home_path) else {
            continue;
        };
        if let Err(err) = give_back_path(&home, in_home, &owner) {
            // Not the logger, whose thread-local buffer is gone by now.
            writeln!(stderr(), "Failed to give back {}: {err}", path.display()).ok();
        }
    }
}

/// Gives what is root's on the way from `home` down to `path` to `owner`. Each step opens the next
/// name in the directory opened before and follows no link, so that nothing outside the home can be
/// given away, even if the user replaces a directory meanwhile.
fn give_back_path(home: &File, path: &Path, owner: &Metadata) -> Result<()> {
    let mut parent = home.try_clone()?;
    for name in path.components() {
        // `..` would leave the home.
        let Component::Normal(name) = name else {
            return Ok(());
        };
        let name = CString::new(name.as_bytes())?;
        let flags = libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC;
        let fd = unsafe { libc::openat(parent.as_raw_fd(), name.as_ptr(), flags) };
        if fd < 0 {
            let err = Error::last_os_error();
            return match err.raw_os_error() {
                Some(libc::ENOENT | libc::ELOOP) => Ok(()),
                _ => Err(err),
            };
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let meta = file.metadata()?;
        // A file with a second name may be one of the system's.
        if meta.uid() == 0 && (meta.is_dir() || meta.nlink() == 1) {
            fchown(&file, Some(owner.uid()), Some(owner.gid()))?;
        }
        parent = file;
    }
    Ok(())
}
