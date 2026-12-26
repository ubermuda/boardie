//! The web app: its files, and pages that come with the data they show.
use base64::prelude::*;
use include_dir::{Dir, include_dir};
use regex::Regex;
use sha2::{Digest, Sha256};
use std::collections::HashMap;

static DIST: Dir = include_dir!("$CARGO_MANIFEST_DIR/../../../internal/web/dist");

pub struct Web {
    /// The page in four parts: up to what is added to the head, the title, the data, and the rest.
    parts: [String; 4],
    pub policy: String,
    /// Names without their hash, and the address.
    assets: HashMap<String, String>,
}

pub struct File {
    pub kind: &'static str,
    pub encoding: Option<&'static str>,
    pub bytes: &'static [u8],
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&#34;").replace('\'', "&#39;")
}

fn cut<'a>(s: &'a str, at: &str) -> (&'a str, &'a str) {
    s.split_once(at).unwrap_or_else(|| panic!("the page has no {at}"))
}

impl Web {
    pub fn new(url: &str) -> Web {
        let index = DIST.get_file("index.html").expect("the web app isn't built").contents_utf8().unwrap();
        let index = index.replacen("<!--head-->", &format!("<meta property=\"og:image\" content=\"{}/icon-maskable-512.png\"><!--head-->", escape(url)), 1);
        let mut policy = "default-src 'none'; script-src 'self'".to_string();
        for m in Regex::new("(?s)<script>(.*?)</script>").unwrap().captures_iter(&index) {
            policy += &format!(" 'sha256-{}'", BASE64_STANDARD.encode(Sha256::digest(&m[1])));
        }
        policy += "; style-src 'self'; font-src 'self'; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'";
        let hashed = Regex::new(r"^(.+)-[A-Za-z0-9_-]{8}(\.\w+)$").unwrap();
        let mut assets = HashMap::new();
        for f in DIST.get_dir("assets").unwrap().files() {
            let name = f.path().file_name().unwrap().to_str().unwrap();
            if let Some(m) = hashed.captures(name) {
                assets.insert(format!("{}{}", &m[1], &m[2]), format!("/assets/{name}"));
            }
        }
        let (a, rest) = cut(&index, "<title>");
        let (_, rest) = cut(rest, "</title>");
        let (b, rest) = cut(rest, "<!--head-->");
        let (c, rest) = cut(rest, "id=\"boot\">");
        let (_, d) = cut(rest, "</script>");
        let parts = [format!("{a}<title>"), format!("Boardie</title>{b}"), format!("{c}id=\"boot\">"), format!("</script>{d}")];
        Web { parts, policy, assets }
    }

    pub fn page(&self, name: &str, files: &[&str], boot: &str) -> String {
        let [a, b, c, d] = &self.parts;
        let mut p = String::with_capacity(a.len() + b.len() + c.len() + d.len() + boot.len() + 1024);
        p += a;
        if !name.is_empty() {
            p += &escape(name);
            p += " · ";
        }
        p += b;
        p += &format!("<link rel=\"preload\" as=\"font\" type=\"font/woff2\" crossorigin href=\"{}\">", self.assets.get("figtree-latin-wght-normal.woff2").map_or("", |s| s));
        for f in files {
            if let Some(at) = self.assets.get(&format!("{f}.js")) {
                p += &format!("<link rel=\"modulepreload\" crossorigin href=\"{at}\">");
            }
        }
        p += c;
        // No < may end the script early.
        p += &boot.replace('<', "\\u003c");
        p += d;
        p
    }

    pub fn file(&self, path: &str, accept: &str) -> Option<File> {
        let kind = match path.rsplit_once('.')?.1 {
            "js" => "text/javascript; charset=utf-8",
            "css" => "text/css; charset=utf-8",
            "svg" => "image/svg+xml",
            "png" => "image/png",
            "woff2" => "font/woff2",
            "json" => "application/json",
            "txt" => "text/plain; charset=utf-8",
            "gz" => "application/gzip",
            _ => return None,
        };
        for (encoding, end) in [("br", "br"), ("gzip", "gz")] {
            if accept.contains(encoding)
                && let Some(f) = DIST.get_file(format!("{path}.{end}"))
            {
                return Some(File { kind, encoding: Some(encoding), bytes: f.contents() });
            }
        }
        DIST.get_file(path).map(|f| File { kind, encoding: None, bytes: f.contents() })
    }
}
