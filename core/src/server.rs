//! Runs a language server and frames its messages.
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{ChildStdin, Command, Stdio};
use std::sync::mpsc::{Sender, channel};
use std::time::Duration;

#[derive(serde::Deserialize)]
pub struct Launch {
    program: String,
    args: Vec<String>,
    folder: String,
    path: String,
    log: String,
}

pub struct Server {
    input: Option<Sender<Vec<u8>>>,
    _alive: ChildStdin,
}

unsafe extern "C" {
    fn kill(pid: i32, signal: i32) -> i32;
    fn fcntl(file: i32, command: i32, ...) -> i32;
}
const F_SETNOSIGPIPE: i32 = 73;

/// The next message, or nothing once the stream ends or stops making sense.
fn read(from: &mut impl BufRead) -> Option<Vec<u8>> {
    let mut length: Option<usize> = None;
    loop {
        let mut line = String::new();
        if from.read_line(&mut line).ok()? == 0 {
            return None;
        }
        let line = line.trim();
        if line.is_empty() {
            if length.is_some() { break } else { continue }
        }
        if let Some((name, value)) = line.split_once(':')
            && name.eq_ignore_ascii_case("content-length")
        {
            length = value.trim().parse().ok()
        }
    }
    // Grows as it arrives, so a nonsense length cannot claim all memory.
    let mut body = Vec::new();
    from.take(length? as u64).read_to_end(&mut body).ok()?;
    (body.len() as u64 == length? as u64).then_some(body)
}

impl Server {
    pub fn start(launch: Launch, event: impl Fn(Option<Vec<u8>>) + Send + 'static) -> Result<Server, String> {
        let log = File::create(&launch.log)
            .map(Stdio::from)
            .unwrap_or_else(|_| Stdio::null());
        // Its own process group, so whatever it starts can be ended with it.
        let mut child = Command::new(&launch.program)
            .args(&launch.args)
            .current_dir(&launch.folder)
            .env("PATH", &launch.path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(log)
            .process_group(0)
            .spawn()
            .map_err(|e| e.to_string())?;
        let (mut stdin, stdout) = (child.stdin.take().unwrap(), child.stdout.take().unwrap());
        // Writing to a server that has died is an error, and not a signal that ends Pluto.
        unsafe { fcntl(std::os::fd::AsRawFd::as_raw_fd(&stdin), F_SETNOSIGPIPE, 1) };
        let (input, queue) = channel::<Vec<u8>>();
        std::thread::spawn(move || {
            for m in queue {
                if write!(stdin, "Content-Length: {}\r\n\r\n", m.len())
                    .and_then(|_| stdin.write_all(&m))
                    .and_then(|_| stdin.flush())
                    .is_err()
                {
                    break;
                }
            }
        });
        let group = child.id() as i32;
        // Ends a server that does not stop by itself once nothing holds this pipe any more, which is also so after Pluto quits or crashes.
        let mut watcher = match Command::new("/bin/sh")
            .args(["-c", "read x; sleep 1.5; kill -9 -- -$0", &group.to_string()])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
        {
            Ok(w) => w,
            Err(e) => {
                unsafe { kill(-group, 9) };
                let _ = child.wait();
                return Err(e.to_string());
            }
        };
        let alive = watcher.stdin.take().unwrap();
        std::thread::spawn(move || {
            let mut out = BufReader::with_capacity(1 << 16, stdout);
            while let Some(m) = read(&mut out) {
                event(Some(m))
            }
            let _ = watcher.kill();
            let _ = watcher.wait();
            unsafe { kill(-group, 15) }; // before `wait`, while the number is certainly still its own
            let end = std::time::Instant::now() + Duration::from_secs(1);
            while std::time::Instant::now() < end {
                if let Ok(Some(_)) = child.try_wait() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20))
            }
            if let Ok(None) = child.try_wait() {
                unsafe { kill(-group, 9) };
                let _ = child.wait();
            }
            event(None);
        });
        Ok(Server {
            input: Some(input),
            _alive: alive,
        })
    }
    pub fn send(&self, message: Vec<u8>) {
        if let Some(i) = &self.input {
            let _ = i.send(message);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn frames() {
        let mut s =
            &b"Content-Length: 2\r\nContent-Type: x\r\n\r\n{}content-length: 3\r\n\r\n[1]Content-Length: 9\r\n\r\ncut"
                [..];
        assert_eq!(read(&mut s).unwrap(), b"{}");
        assert_eq!(read(&mut s).unwrap(), b"[1]");
        assert!(read(&mut s).is_none());
    }
    #[test]
    fn echoes_and_ends() {
        let (tx, rx) = channel();
        let s = Server::start(
            Launch {
                program: "/bin/cat".into(),
                args: vec![],
                folder: "/".into(),
                path: "/bin".into(),
                log: "/dev/null".into(),
            },
            move |m| {
                let _ = tx.send(m);
            },
        )
        .unwrap();
        s.send(b"{\"a\":1}".to_vec());
        assert_eq!(rx.recv_timeout(Duration::from_secs(5)).unwrap().unwrap(), b"{\"a\":1}");
        drop(s);
        assert!(rx.recv_timeout(Duration::from_secs(5)).unwrap().is_none());
        // One that ignores being asked is ended anyway.
        let (tx, rx) = channel();
        let s = Server::start(
            Launch {
                program: "/bin/sh".into(),
                args: vec!["-c".into(), "trap '' TERM; while :; do sleep 0.2; done".into()],
                folder: "/".into(),
                path: "/bin".into(),
                log: "/dev/null".into(),
            },
            move |m| {
                let _ = tx.send(m);
            },
        )
        .unwrap();
        drop(s);
        assert!(rx.recv_timeout(Duration::from_secs(5)).unwrap().is_none());
        assert!(
            Server::start(
                Launch {
                    program: "/no/such".into(),
                    args: vec![],
                    folder: "/".into(),
                    path: "".into(),
                    log: "/dev/null".into()
                },
                |_| {}
            )
            .is_err()
        );
    }
}
