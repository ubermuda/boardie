//! Asks a server for things and measures how long the answers take. Used by ../bench.mjs.
//!   load <port> <cookie> requests <connections> <seconds> <lines with method, path and body>
//!   load <port> <cookie> live <followers> <events> <path to follow> <lines as above>
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::mpsc;

static EDITS: AtomicUsize = AtomicUsize::new(0);

struct Client {
    s: TcpStream,
    buf: Vec<u8>,
    len: usize,
}

struct Answer {
    status: u16,
    size: usize,
}

fn find(b: &[u8], what: &[u8]) -> Option<usize> {
    b.windows(what.len()).position(|w| w == what)
}

impl Client {
    async fn new(port: &str) -> Client {
        let s = TcpStream::connect(format!("127.0.0.1:{port}")).await.expect("connecting");
        s.set_nodelay(true).unwrap();
        Client { s, buf: vec![0; 1 << 17], len: 0 }
    }

    async fn more(&mut self) {
        if self.len == self.buf.len() {
            self.buf.resize(self.len * 2, 0);
        }
        let n = self.s.read(&mut self.buf[self.len..]).await.expect("reading");
        assert!(n > 0, "the server closed the connection");
        self.len += n;
    }

    fn take(&mut self, n: usize) {
        self.buf.copy_within(n..self.len, 0);
        self.len -= n;
    }

    /// The status, and the length of the body when it is said.
    async fn head(&mut self) -> (u16, Option<usize>) {
        let end = loop {
            if let Some(i) = find(&self.buf[..self.len], b"\r\n\r\n") {
                break i;
            }
            self.more().await;
        };
        let head = String::from_utf8_lossy(&self.buf[..end]).to_ascii_lowercase();
        let status = head[9..12].parse().unwrap();
        let length = head.split("\r\n").find_map(|l| l.strip_prefix("content-length: ")).map(|n| n.parse().unwrap());
        self.take(end + 4);
        (status, if status == 204 { Some(0) } else { length })
    }

    async fn ask(&mut self, request: &[u8]) -> Answer {
        // A number that is new every time goes where the marks are, so each edit changes something.
        let mut own;
        let request = if let Some(i) = find(&request[request.len().saturating_sub(400)..], b"@@@@@@@@").map(|i| i + request.len().saturating_sub(400)) {
            own = request.to_vec();
            own[i..i + 8].copy_from_slice(format!("{:08}", EDITS.fetch_add(1, Relaxed)).as_bytes());
            &own
        } else {
            request
        };
        self.s.write_all(request).await.unwrap();
        let (status, length) = self.head().await;
        let Some(size) = length else {
            // In chunks. Everything is read before it is counted, so nothing moves in between.
            let (mut at, mut size) = (0, 0);
            loop {
                let line = loop {
                    if let Some(i) = find(&self.buf[at..self.len.min(at + 20).max(at)], b"\r\n") {
                        break i;
                    }
                    self.more().await;
                };
                let n = usize::from_str_radix(std::str::from_utf8(&self.buf[at..at + line]).unwrap(), 16).unwrap();
                let end = at + line + 2 + n + 2;
                while self.len < end {
                    self.more().await;
                }
                at = end;
                size += n;
                if n == 0 {
                    self.take(at);
                    return Answer { status, size };
                }
            }
        };
        while self.len < size {
            self.more().await;
        }
        self.take(size);
        Answer { status, size }
    }
}

fn request(port: &str, cookie: &str, line: &str) -> Vec<u8> {
    let mut p = line.splitn(3, ' ');
    let (method, path, body) = (p.next().unwrap(), p.next().unwrap(), p.next().unwrap_or(""));
    let mut r = format!("{method} {path} HTTP/1.1\r\nHost: localhost:{port}\r\nAccept-Encoding: gzip, deflate, br\r\nCookie: {cookie}\r\nSec-Fetch-Site: same-origin\r\n");
    if !body.is_empty() {
        r += &format!("Content-Type: application/json\r\nContent-Length: {}\r\n", body.len());
    }
    (r + "\r\n" + body).into_bytes()
}

fn report(mut t: Vec<f64>, seconds: f64, size: usize) {
    t.sort_by(f64::total_cmp);
    let at = |p: f64| t[((t.len() as f64 * p) as usize).min(t.len() - 1)];
    println!("{}", serde_json::json!({ "n": t.len(), "seconds": seconds, "p50": at(0.5), "p90": at(0.9), "p99": at(0.99), "max": t[t.len() - 1], "size": size }));
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let (port, cookie, count) = (a[0].clone(), a[1].clone(), a[3].parse::<usize>().unwrap());
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as usize;
    EDITS.store(now * 100 % 100_000_000, Relaxed);
    let lines = |file: &str| -> Arc<Vec<Vec<u8>>> { Arc::new(std::fs::read_to_string(file).unwrap().lines().map(|l| request(&port, &cookie, l)).collect()) };
    if a[2] == "requests" {
        let (seconds, all, next) = (a[4].parse::<f64>().unwrap(), lines(&a[5]), Arc::new(AtomicUsize::new(0)));
        let began = Instant::now();
        let mut tasks = vec![];
        for _ in 0..count {
            let (port, all, next) = (port.clone(), all.clone(), next.clone());
            tasks.push(tokio::spawn(async move {
                let mut c = Client::new(&port).await;
                let (mut times, mut size) = (vec![], 0);
                while began.elapsed().as_secs_f64() < seconds {
                    let r = &all[next.fetch_add(1, Relaxed) % all.len()];
                    let t = Instant::now();
                    let answer = c.ask(r).await;
                    times.push(t.elapsed().as_secs_f64() * 1e3);
                    assert!(answer.status < 300, "{} for {}", answer.status, String::from_utf8_lossy(&r[..80.min(r.len())]));
                    size = answer.size;
                }
                (times, size)
            }));
        }
        let (mut times, mut size) = (vec![], 0);
        for t in tasks {
            let (mut some, s) = t.await.unwrap();
            times.append(&mut some);
            size = s;
        }
        report(times, began.elapsed().as_secs_f64(), size);
        return;
    }
    // Follows the live stream many times, makes changes, and measures until each follower has each.
    let (events, path, all) = (a[4].parse::<usize>().unwrap(), &a[5], lines(&a[6]));
    let (tell, mut told) = mpsc::unbounded_channel::<Option<Instant>>();
    for _ in 0..count {
        let (mut c, tell) = (Client::new(&port).await, tell.clone());
        c.s.write_all(&request(&port, &cookie, &format!("GET {path}"))).await.unwrap();
        tokio::spawn(async move {
            assert_eq!(c.head().await.0, 200);
            let mut ready = false;
            loop {
                while let Some(i) = find(&c.buf[..c.len], b"\n\n") {
                    let now = Instant::now();
                    if find(&c.buf[..i], b"event: change").is_some() {
                        tell.send(Some(now)).unwrap();
                    } else if !ready {
                        ready = true;
                        tell.send(None).unwrap();
                    }
                    c.take(i + 2);
                }
                c.more().await;
            }
        });
    }
    for _ in 0..count {
        assert!(told.recv().await.unwrap().is_none());
    }
    println!("ready");
    // Until the script has measured the memory.
    std::io::stdin().read_line(&mut String::new()).unwrap();
    let mut c = Client::new(&port).await;
    let (mut each, mut last) = (vec![], vec![]);
    let began = Instant::now();
    for e in 0..events {
        let t = Instant::now();
        assert!(c.ask(&all[e % all.len()]).await.status < 300);
        let mut latest = 0f64;
        for _ in 0..count {
            let at = tokio::time::timeout(Duration::from_secs(5), told.recv()).await.expect("an event didn't arrive").unwrap().unwrap();
            latest = at.duration_since(t).as_secs_f64() * 1e3;
            each.push(latest);
        }
        last.push(latest);
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    let seconds = began.elapsed().as_secs_f64();
    report(each, seconds, 0);
    report(last, seconds, 0);
}
