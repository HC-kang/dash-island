//! The island owns the only end of this socket outside the dashboard. No
//! listener, address, credential file or additional supervisor process.
use std::ffi::{CStr, OsStr};
use std::io::{self, Read, Write};
use std::os::fd::{BorrowedFd, IntoRawFd, OwnedFd, RawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixStream;
use std::process::{Command, Stdio};
use std::time::Duration;

const MAX: usize = 65536;

fn spawn(path: &OsStr) -> io::Result<UnixStream> {
    let (island, view) = UnixStream::pair()?;
    let mut cmd = Command::new(path);
    // Do not pass a terminal's provider environment to the view. Inherited
    // stdin is a private bidirectional socket. Close all other stdio.
    cmd.env_clear();
    for k in [
        "HOME",
        "CFFIXED_USER_HOME",
        "TMPDIR",
        "LANG",
        "USER",
        "LOGNAME",
    ] {
        if let Some(v) = std::env::var_os(k) {
            cmd.env(k, v);
        }
    }
    let mut child = cmd
        .env("PATH", "/usr/bin:/bin")
        .stdin(Stdio::from(OwnedFd::from(view)))
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    std::thread::Builder::new()
        .name("dashboard-wait".into())
        .spawn(move || {
            let _ = child.wait();
        })?;
    Ok(island)
}

// SAFETY: Swift supplies a NUL-terminated file-system path for the duration of this call.
#[no_mangle]
unsafe extern "C" fn island_start_view(path: *const std::ffi::c_char) -> RawFd {
    let path = OsStr::from_bytes(unsafe { CStr::from_ptr(path) }.to_bytes());
    spawn(path).map(IntoRawFd::into_raw_fd).unwrap_or(-1)
}

fn receive(mut stream: &UnixStream, buf: &mut [u8]) -> io::Result<usize> {
    let mut header = [0u8; 4];
    stream.read_exact(&mut header)?;
    let size = u32::from_be_bytes(header) as usize;
    if size == 0 || size > buf.len().min(MAX) {
        return Err(io::ErrorKind::InvalidData.into());
    }
    stream.read_exact(&mut buf[..size])?;
    Ok(size)
}

fn send(mut stream: &UnixStream, msg: &[u8]) -> io::Result<()> {
    if msg.is_empty() || msg.len() > MAX {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    stream.set_write_timeout(Some(Duration::from_millis(500)))?;
    stream.write_all(&(msg.len() as u32).to_be_bytes())?;
    stream.write_all(msg)
}

// SAFETY: The Swift channel owns the descriptor until both I/O queues
// release it. The slices are valid only during the synchronous transfers.
#[no_mangle]
unsafe extern "C" fn island_read(fd: RawFd, buf: *mut u8, len: usize) -> i32 {
    let Ok(owned) = (unsafe { BorrowedFd::borrow_raw(fd) }).try_clone_to_owned() else {
        return -1;
    };
    let s = UnixStream::from(owned);
    let dst = unsafe { std::slice::from_raw_parts_mut(buf, len) };
    receive(&s, dst).map(|n| n as i32).unwrap_or(-1)
}

#[no_mangle]
unsafe extern "C" fn island_write(fd: RawFd, buf: *const u8, len: usize) -> i32 {
    let Ok(owned) = (unsafe { BorrowedFd::borrow_raw(fd) }).try_clone_to_owned() else {
        return -1;
    };
    let s = UnixStream::from(owned);
    let src = unsafe { std::slice::from_raw_parts(buf, len) };
    if send(&s, src).is_ok() {
        0
    } else {
        -1
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ordered_frames_and_eof() {
        let (a, b) = UnixStream::pair().unwrap();
        send(&a, b"one").unwrap();
        send(&a, "그룹".as_bytes()).unwrap();
        drop(a);
        let mut bytes = [0; 64];
        let n = receive(&b, &mut bytes).unwrap();
        assert_eq!(&bytes[..n], b"one");
        let n = receive(&b, &mut bytes).unwrap();
        assert_eq!(&bytes[..n], "그룹".as_bytes());
        assert!(receive(&b, &mut bytes).is_err());
    }
    #[test]
    fn malformed_frames_do_not_allocate() {
        for header in [0, 3, u32::MAX] {
            let (mut a, b) = UnixStream::pair().unwrap();
            a.write_all(&header.to_be_bytes()).unwrap();
            a.write_all(b"x").unwrap();
            drop(a);
            assert!(receive(&b, &mut [0; 16]).is_err());
        }
    }
    #[test]
    fn missing_view() {
        assert!(spawn(OsStr::new("/missing-island-helper")).is_err());
    }
}
