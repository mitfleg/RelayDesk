// macOS Network Relay uses TLS raw public keys. Only the local relay handshake
// terminates here. The origin TLS session stays between the client and Claude.
mod check;
use bytes::Bytes;
use check::Checks;
use http::{Method, Request, Response, StatusCode};
use http_body_util::Empty;
use hyper::{body::Incoming, server::conn::http2, service::service_fn};
use hyper_util::rt::{TokioExecutor, TokioIo};
use rustls::{
    pki_types::{CertificateDer, PrivateKeyDer},
    server::AlwaysResolvesServerRawPublicKeys,
    sign::CertifiedKey,
};
use std::{
    convert::Infallible,
    error::Error,
    io::{self, Read},
    path::PathBuf,
    process::Stdio,
    sync::Arc,
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    process::Command,
    signal::unix::{signal, SignalKind},
    sync::{oneshot, Semaphore},
    time::timeout,
};
use tokio_rustls::TlsAcceptor;

type Failure = Box<dyn Error + Send + Sync>;
type Reply = Response<Empty<Bytes>>;
const LOCAL: std::net::Ipv4Addr = std::net::Ipv4Addr::LOCALHOST;
const HANDSHAKE: Duration = Duration::from_secs(8);

fn tls_acceptor(path: PathBuf) -> Result<TlsAcceptor, Failure> {
    let key = PrivateKeyDer::try_from(std::fs::read(path)?)?;
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let signing_key = provider.key_provider.load_private_key(key)?;
    let spki = signing_key
        .public_key()
        .ok_or("missing public key")?
        .as_ref()
        .to_vec();
    let identity = CertifiedKey::new(vec![CertificateDer::from(spki)], signing_key);
    let resolver = AlwaysResolvesServerRawPublicKeys::new(Arc::new(identity));
    let mut config = rustls::ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_no_client_auth()
        .with_cert_resolver(Arc::new(resolver));
    config.alpn_protocols = vec![b"h2".to_vec()];
    Ok(TlsAcceptor::from(Arc::new(config)))
}

fn response(status: StatusCode) -> Reply {
    let mut reply = Response::new(Empty::new());
    *reply.status_mut() = status;
    reply
}

async fn open_gateway(port: u16, authority: &str) -> io::Result<TcpStream> {
    let mut stream = TcpStream::connect((LOCAL, port)).await?;
    stream
        .write_all(format!("CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n").as_bytes())
        .await?;
    // Do not read beyond the CONNECT header into the TLS stream.
    let mut header = Vec::new();
    while header.len() < 8192 {
        header.push(stream.read_u8().await?);
        if header.ends_with(b"\r\n\r\n") {
            let status = header.split(|&b| b == b' ').nth(1);
            if status == Some(b"200") {
                return Ok(stream);
            }
            break;
        }
    }
    Err(io::Error::other("gateway denied CONNECT"))
}

async fn connect(
    mut request: Request<Incoming>,
    gateway: u16,
    domains: Arc<Vec<String>>,
    streams: Arc<Semaphore>,
    checks: Arc<Checks>,
) -> Result<Reply, Infallible> {
    let Some(authority) = request.uri().authority() else {
        return Ok(response(StatusCode::BAD_REQUEST));
    };
    let host = authority.host().trim_end_matches('.').to_ascii_lowercase();
    if request.method() != Method::CONNECT
        || authority.port_u16() != Some(443)
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
        || !domains.iter().any(|domain| {
            host == *domain || host.strip_suffix(domain).is_some_and(|p| p.ends_with('.'))
        })
    {
        return Ok(response(StatusCode::FORBIDDEN));
    }
    if host.ends_with(".relaydesk-check.claude.ai") {
        checks.observe("safari", &host);
        return Ok(response(StatusCode::BAD_GATEWAY));
    }
    let Ok(permit) = streams.try_acquire_owned() else {
        return Ok(response(StatusCode::SERVICE_UNAVAILABLE));
    };
    let Ok(Ok(mut upstream)) =
        timeout(HANDSHAKE, open_gateway(gateway, &format!("{host}:443"))).await
    else {
        return Ok(response(StatusCode::BAD_GATEWAY));
    };
    let upgrade = hyper::upgrade::on(&mut request);
    tokio::spawn(async move {
        let _permit = permit;
        if let Ok(Ok(io)) = timeout(HANDSHAKE, upgrade).await {
            let mut client = TokioIo::new(io);
            let _ = tokio::io::copy_bidirectional(&mut client, &mut upstream).await;
        }
    });
    Ok(response(StatusCode::OK))
}

async fn serve(
    listener: TcpListener,
    tls: TlsAcceptor,
    gateway: u16,
    domains: Arc<Vec<String>>,
    checks: Arc<Checks>,
) -> io::Result<()> {
    let sockets = Arc::new(Semaphore::new(64));
    let streams = Arc::new(Semaphore::new(128));
    loop {
        let (socket, _) = listener.accept().await?;
        let Ok(permit) = sockets.clone().try_acquire_owned() else {
            continue;
        };
        let (tls, domains, streams, checks) = (
            tls.clone(),
            domains.clone(),
            streams.clone(),
            checks.clone(),
        );
        tokio::spawn(async move {
            let _permit = permit;
            if let Ok(Ok(socket)) = timeout(HANDSHAKE, tls.accept(socket)).await {
                let service = service_fn(move |request| {
                    connect(
                        request,
                        gateway,
                        domains.clone(),
                        streams.clone(),
                        checks.clone(),
                    )
                });
                let _ = http2::Builder::new(TokioExecutor::new())
                    .max_concurrent_streams(32)
                    .max_header_list_size(16384)
                    .serve_connection(TokioIo::new(socket), service)
                    .await;
            }
        });
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Failure> {
    let mut args = std::env::args().skip(1);
    let root = PathBuf::from(args.next().ok_or("runtime directory missing")?);
    let gateway: u16 = args.next().ok_or("gateway port missing")?.parse()?;
    let port: u16 = args.next().ok_or("relay port missing")?.parse()?;
    let check_port: u16 = args.next().ok_or("check port missing")?.parse()?;
    let checks = Arc::new(Checks::new(args.next().ok_or("check token missing")?)?);
    let check_listener = TcpListener::bind((LOCAL, check_port)).await?;
    let domains: Vec<_> = args.collect();
    if gateway == 0 || port == 0 || domains.is_empty() {
        return Err("invalid relay settings".into());
    }
    let tls = tls_acceptor(root.join("relay-key.der"))?;
    let listener = TcpListener::bind((LOCAL, port)).await?;
    let mut terminated = signal(SignalKind::terminate())?;
    let (end, owner_gone) = oneshot::channel();
    std::thread::spawn(move || {
        let _ = io::copy(&mut io::stdin().lock().take(u64::MAX), &mut io::sink());
        let _ = end.send(());
    });
    let binary = std::env::current_exe()?.with_file_name("mihomo");
    let mut router = Command::new(binary)
        .arg("-d")
        .arg(&root)
        .arg("-f")
        .arg(root.join("guard.json"))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()?;
    let result = tokio::select! {
        _ = owner_gone => Ok(()),
        _ = terminated.recv() => Ok(()),
        status = router.wait() => return Err(format!("Mihomo exited: {:?}", status?).into()),
        result = serve(listener, tls, gateway, Arc::new(domains),checks.clone()) => result,
        result = checks.serve(check_listener) => result,
    };
    let _ = router.kill().await;
    result?;
    Ok(())
}
