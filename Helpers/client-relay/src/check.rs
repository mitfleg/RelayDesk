// A challenge is unique to this helper run. The local page never loads user
// content and the synthetic CONNECT never leaves this machine via RelayDesk.
use super::{Failure, HANDSHAKE, LOCAL};
use std::sync::{Arc, Mutex};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::Semaphore,
    time::timeout,
};

pub struct Checks {
    token: String,
    chrome: Mutex<(String, bool)>,
    safari: Mutex<(String, bool)>,
}
impl Checks {
    pub fn new(token: String) -> Result<Self, Failure> {
        if token.len() != 32 || !token.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("invalid check token".into());
        }
        Ok(Self {
            token,
            chrome: Mutex::default(),
            safari: Mutex::default(),
        })
    }
    fn state(&self, client: &str) -> &Mutex<(String, bool)> {
        if client == "chrome" {
            &self.chrome
        } else {
            &self.safari
        }
    }
    pub fn observe(&self, client: &str, host: &str) -> bool {
        let mut state = self.state(client).lock().unwrap();
        if state.0.is_empty() || host != format!("{}-{}.relaydesk-check.claude.ai", client, state.0)
        {
            return false;
        }
        if !state.1 {
            state.1 = true;
            println!("checked {client} {}", state.0);
        }
        true
    }
    async fn respond(&self, mut socket: TcpStream, port: u16) -> Result<(), Failure> {
        let mut header = Vec::new();
        while !header.ends_with(b"\r\n\r\n") {
            if header.len() >= 8192 {
                return Ok(());
            }
            header.push(socket.read_u8().await?);
        }
        let head = std::str::from_utf8(&header)?;
        let mut request = head.lines().next().unwrap_or("").split_whitespace();
        let method = request.next().unwrap_or("");
        let path = request.next().unwrap_or("");
        let (status, body) = if method == "CONNECT"
            && path
                .strip_suffix(":443")
                .is_some_and(|h| self.observe("chrome", h))
        {
            ("502 Bad Gateway", String::new())
        } else if method == "GET"
            && head.lines().any(|line| {
                line.split_once(':').is_some_and(|(k, v)| {
                    k.eq_ignore_ascii_case("host") && v.trim() == format!("127.0.0.1:{port}")
                })
            })
        {
            let path = path.trim_start_matches('/');
            let mut fields = path.split('/');
            let (client, token, nonce, action) =
                (fields.next(), fields.next(), fields.next(), fields.next());
            let nonce = nonce.filter(|n| n.len() == 32 && n.bytes().all(|b| b.is_ascii_hexdigit()));
            match (client, token, nonce, action) {
                (Some(c @ ("safari" | "chrome")), Some(t), Some(n), None) if t == self.token => {
                    *self.state(c).lock().unwrap() = (n.to_string(), false);
                    (
                        "200 OK",
                        format!(
                            r#"<!doctype html><html lang="ru"><meta charset="utf-8"><title>RelayDesk</title><p id="result">Проверяем маршрут Claude…</p>
<script>fetch("https://{}/",{{mode:"no-cors",credentials:"omit",referrerPolicy:"no-referrer"}}).catch(()=>{{}});
let attempts=0;const timer=setInterval(async()=>{{try{{const r=await fetch(location.pathname+"/result");if(await r.text()==="ok"){{clearInterval(timer);document.querySelector("p").textContent="Маршрут подтверждён. Можно закрыть вкладку.";if(location.hash.slice(1)==="auto")window.close();return;}}}}catch(e){{}}if(++attempts>=20){{clearInterval(timer);document.querySelector("p").textContent="Маршрут не подтверждён. Проверьте профиль macOS и перезапустите браузер.";}}}},500);</script></html>"#,
                            format_args!("{c}-{n}.relaydesk-check.claude.ai")
                        ),
                    )
                }
                (Some(c @ ("safari" | "chrome")), Some(t), Some(n), Some("result"))
                    if t == self.token =>
                {
                    let state = self.state(c).lock().unwrap();
                    (
                        "200 OK",
                        if state.0 == n && state.1 {
                            "ok"
                        } else {
                            "pending"
                        }
                        .into(),
                    )
                }
                _ => ("404 Not Found", String::new()),
            }
        } else {
            ("403 Forbidden", String::new())
        };
        let reply=format!("HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",body.len());
        socket.write_all(reply.as_bytes()).await?;
        Ok(())
    }
    pub async fn serve(self: Arc<Self>, listener: TcpListener) -> std::io::Result<()> {
        let port = listener.local_addr()?.port();
        let slots = Arc::new(Semaphore::new(32));
        loop {
            let (socket, peer) = listener.accept().await?;
            if peer.ip() != LOCAL {
                continue;
            }
            let Ok(slot) = slots.clone().try_acquire_owned() else {
                continue;
            };
            let checks = self.clone();
            tokio::spawn(async move {
                let _slot = slot;
                let _ = timeout(HANDSHAKE, checks.respond(socket, port)).await;
            });
        }
    }
}
