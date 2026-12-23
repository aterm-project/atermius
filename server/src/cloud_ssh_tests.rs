use super::*;
use crate::cloud_tests::{Account, World};
use axum::http::Method;
use futures_util::{SinkExt, StreamExt};
use tokio_tungstenite::{connect_async, tungstenite::Message as WsMessage};
use uuid::Uuid;

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

#[cfg(unix)]
#[tokio::test]
#[ignore = "requires an installed OpenSSH sshd and an isolated local SSH fixture"]
async fn cloud_ssh_openssh_interoperability() {
    use std::{
        fs,
        os::unix::fs::PermissionsExt,
        process::{Child, Command, Stdio},
    };
    struct Fixture {
        child: Child,
        root: std::path::PathBuf,
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = self.child.kill();
            let _ = self.child.wait();
            let _ = fs::remove_dir_all(&self.root);
        }
    }
    let root = std::env::temp_dir().join(format!("atermius-cloud-openssh-{}", Uuid::new_v4()));
    fs::create_dir(&root).unwrap();
    fs::set_permissions(&root, fs::Permissions::from_mode(0o700)).unwrap();
    let private = include_str!("../tests/fixtures/fcm_test_private.pem");
    let key_file = root.join("fixture-key");
    fs::write(&key_file, private).unwrap();
    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o600)).unwrap();
    let public = Command::new("ssh-keygen")
        .args(["-y", "-f"])
        .arg(&key_file)
        .output()
        .unwrap();
    assert!(public.status.success());
    let authorized = root.join("authorized_keys");
    fs::write(&authorized, public.stdout).unwrap();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    drop(listener);
    let config = root.join("sshd_config");
    fs::write(&config, format!(
        "Port {}\nListenAddress 127.0.0.1\nHostKey {}\nPidFile {}\nAuthorizedKeysFile {}\nStrictModes no\nUsePAM no\nPermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPrintMotd no\nPrintLastLog no\nAllowTcpForwarding no\nX11Forwarding no\nForceCommand /bin/sh\nLogLevel ERROR\n",
        addr.port(), key_file.display(), root.join("sshd.pid").display(), authorized.display(),
    )).unwrap();
    let stderr = fs::File::create(root.join("sshd.log")).unwrap();
    let child = Command::new("/usr/sbin/sshd")
        .args(["-D", "-e", "-f"])
        .arg(&config)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(stderr)
        .spawn()
        .unwrap();
    let fixture = Fixture { child, root };
    timeout(Duration::from_secs(5), async {
        while tokio::net::TcpStream::connect(addr).await.is_err() {
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .expect("isolated OpenSSH listener did not start");
    let user = Command::new("id").arg("-un").output().unwrap();
    let key = russh::keys::decode_secret_key(private, None).unwrap();
    let req = StartRequest {
        session_id: Uuid::new_v4().to_string(),
        host_id: Uuid::new_v4().to_string(),
        host_name: "isolated OpenSSH".into(),
        window_name: "interop".into(),
        target_host: addr.ip().to_string(),
        target_port: addr.port(),
        username: String::from_utf8(user.stdout).unwrap().trim().to_owned(),
        fingerprint: key
            .public_key()
            .fingerprint(russh::keys::HashAlg::Sha256)
            .to_string(),
        password: None,
        private_key: Some(private.to_owned()),
        passphrase: None,
        columns: 80,
        rows: 24,
    };
    let (ssh, mut channel) = timeout(Duration::from_secs(8), open_ssh(&req, addr.ip()))
        .await
        .unwrap()
        .expect("authenticated OpenSSH must accept PTY and shell requests");
    channel
        .data_bytes(b"printf '__OPENSSH_%s__\\n' 'READY'\r".to_vec())
        .await
        .unwrap();
    timeout(Duration::from_secs(5), async {
        let mut output = Vec::new();
        loop {
            match channel.wait().await {
                Some(ChannelMsg::Data { data }) => output.extend_from_slice(&data),
                Some(ChannelMsg::Close | ChannelMsg::Eof) | None => {
                    panic!("OpenSSH PTY closed early")
                }
                _ => {}
            }
            if String::from_utf8_lossy(&output).contains("__OPENSSH_READY__") {
                break;
            }
        }
    })
    .await
    .expect("OpenSSH shell did not execute the command");
    ssh.disconnect(russh::Disconnect::ByApplication, "", "en")
        .await
        .unwrap();
    drop(fixture);
}

fn room(
    world: &World,
    account: &Account,
    vault: &str,
    host: &str,
) -> (Arc<Room>, mpsc::Receiver<Command>) {
    let (commands, rx) = mpsc::channel(64);
    let room = Arc::new(Room {
        id: Uuid::new_v4().to_string(),
        user_id: account.user_id.clone(),
        vault_id: vault.to_owned(),
        host_id: host.to_owned(),
        host_name: "test host".into(),
        window_name: "window".into(),
        created_at: crate::now_rfc3339(),
        screen: Mutex::new(Screen {
            parser: vt100::Parser::new(24, 80, 100),
            pending: PendingSequence::default(),
            running: true,
            sequence: 0,
        }),
        events: broadcast::channel(256).0,
        commands,
        stop: watch::channel(false).0,
        attachments: Arc::new(Semaphore::new(8)),
        peers: Mutex::new(Vec::new()),
        collab: Default::default(),
    });
    world
        .state
        .cloud_ssh
        .rooms
        .lock()
        .unwrap()
        .insert(room.id.clone(), room.clone());
    (room, rx)
}
async fn next(ws: &mut Ws) -> Value {
    timeout(Duration::from_secs(3), async {
        loop {
            match ws.next().await.unwrap().unwrap() {
                WsMessage::Text(text) => return serde_json::from_str(&text).unwrap(),
                WsMessage::Ping(data) => {
                    ws.send(WsMessage::Pong(data)).await.unwrap();
                }
                other => panic!("unexpected message: {other:?}"),
            }
        }
    })
    .await
    .unwrap()
}
async fn attach(
    world: &World,
    account: &Account,
    vault: &str,
    room: &Room,
    addr: SocketAddr,
) -> Ws {
    let (status, value) = world
        .bearer(
            account,
            Method::POST,
            &format!("/api/v1/vaults/{vault}/cloud-ssh/{}/ticket", room.id),
            Some(json!({})),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let (mut ws, _) = connect_async(format!("ws://{addr}/cloud-ssh/v1/connect"))
        .await
        .unwrap();
    ws.send(WsMessage::Text(
        value["ticket"].as_str().unwrap().to_owned().into(),
    ))
    .await
    .unwrap();
    ws
}
#[tokio::test]
async fn cloud_ssh_detach_rejoin_sync_windows_and_explicit_end() {
    let world = World::with(|c| c.cloud_ssh_enabled = true).await;
    let owner = world.account("cloud-ssh-owner@example.test").await;
    let other = world.account("cloud-ssh-other@example.test").await;
    let vault = world.vault(&owner, &[(&other, "editor")]).await;
    let (host, _) = world.host(&vault).await;
    let (one, mut commands) = room(&world, &owner, &vault, &host);
    let (two, _commands_two) = room(&world, &owner, &vault, &host);
    let app = crate::router(world.state.clone()).await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let task = tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    let mut a = attach(&world, &owner, &vault, &one, addr).await;
    assert_eq!(next(&mut a).await["type"], "snapshot");
    let mut b = attach(&world, &owner, &vault, &one, addr).await;
    assert_eq!(next(&mut b).await["type"], "snapshot");
    one.publish(b"hello\r\n");
    let first = next(&mut a).await;
    assert_eq!(first, next(&mut b).await);
    assert_eq!(
        STANDARD.decode(first["data"].as_str().unwrap()).unwrap(),
        b"hello\r\n"
    );
    b.send(WsMessage::Text(
        json!({"type":"input","data":STANDARD.encode("from second device")})
            .to_string()
            .into(),
    ))
    .await
    .unwrap();
    assert!(
        matches!(timeout(Duration::from_secs(3), commands.recv()).await.unwrap(), Some(Command::Input(bytes)) if bytes == b"from second device")
    );
    // Automatic replies from the secondary emulator must not be duplicated.
    b.send(WsMessage::Text(
        json!({"type":"input","automatic":true,"data":STANDARD.encode("duplicate")})
            .to_string()
            .into(),
    ))
    .await
    .unwrap();
    a.send(WsMessage::Text(
        json!({"type":"input","automatic":true,"data":STANDARD.encode("primary reply")})
            .to_string()
            .into(),
    ))
    .await
    .unwrap();
    assert!(
        matches!(timeout(Duration::from_secs(3), commands.recv()).await.unwrap(), Some(Command::Input(bytes)) if bytes == b"primary reply")
    );
    a.close(None).await.unwrap();
    b.close(None).await.unwrap();
    one.publish(b"continued while disconnected");
    let mut restored = attach(&world, &owner, &vault, &one, addr).await;
    let snapshot = next(&mut restored).await;
    let bytes = STANDARD.decode(snapshot["data"].as_str().unwrap()).unwrap();
    assert!(String::from_utf8_lossy(&bytes).contains("continued while disconnected"));
    let mut second_device = attach(&world, &owner, &vault, &one, addr).await;
    assert_eq!(next(&mut second_device).await["type"], "snapshot");
    let path = format!("/api/v1/vaults/{vault}/cloud-ssh");
    let (status, value) = world.bearer(&owner, Method::GET, &path, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(value["sessions"].as_array().unwrap().len(), 2);
    let (_, value) = world.bearer(&other, Method::GET, &path, None).await;
    assert!(value["sessions"].as_array().unwrap().is_empty());
    for method in [Method::DELETE, Method::POST] {
        let suffix = if method == Method::POST {
            "/ticket"
        } else {
            ""
        };
        let (status, _) = world
            .bearer(&other, method, &format!("{path}/{}{suffix}", one.id), None)
            .await;
        assert_eq!(status, StatusCode::NOT_FOUND);
    }
    let (status, _) = world
        .bearer(&owner, Method::DELETE, &format!("{path}/{}", one.id), None)
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(next(&mut restored).await["type"], "ended");
    assert_eq!(next(&mut second_device).await["type"], "ended");
    assert!(*one.stop.borrow());
    assert!(!*two.stop.borrow());
    task.abort();
    world.state.db.close().await;
}

#[test]
fn cloud_ssh_snapshot_is_ordered_and_preserves_screen_modes() {
    let (commands, _) = mpsc::channel(1);
    let room = Room {
        id: "test".into(),
        user_id: "u".into(),
        vault_id: "v".into(),
        host_id: "h".into(),
        host_name: "h".into(),
        window_name: "w".into(),
        created_at: "now".into(),
        screen: Mutex::new(Screen {
            parser: vt100::Parser::new(24, 80, 100),
            pending: PendingSequence::default(),
            running: true,
            sequence: 0,
        }),
        events: broadcast::channel(8).0,
        commands,
        stop: watch::channel(false).0,
        attachments: Arc::new(Semaphore::new(8)),
        peers: Mutex::new(Vec::new()),
        collab: Default::default(),
    };
    room.publish(b"\x1b[31mred\x1b[0m\x1b[?2004h");
    let (snapshot, mut events) = room.snapshot();
    room.publish(b"next");
    let frame: Value = serde_json::from_str(&events.try_recv().unwrap()).unwrap();
    assert_eq!(
        frame["sequence"].as_u64().unwrap(),
        snapshot["sequence"].as_u64().unwrap() + 1
    );
    let mut restored = vt100::Parser::new(24, 80, 0);
    restored.process(&STANDARD.decode(snapshot["data"].as_str().unwrap()).unwrap());
    assert_eq!(restored.screen().contents(), "red");
    assert!(restored.screen().bracketed_paste());
    assert_eq!(restored.screen().cursor_position(), (0, 3));
}

struct Echo {
    authenticated: Arc<std::sync::atomic::AtomicUsize>,
}
impl russh::server::Handler for Echo {
    type Error = russh::Error;
    async fn auth_password(
        &mut self,
        user: &str,
        password: &str,
    ) -> Result<russh::server::Auth, Self::Error> {
        self.authenticated
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        Ok(if user == "tester" && password == "ephemeral" {
            russh::server::Auth::Accept
        } else {
            russh::server::Auth::reject()
        })
    }
    async fn channel_open_session(
        &mut self,
        _channel: russh::Channel<russh::server::Msg>,
        reply: russh::server::ChannelOpenHandle,
        _session: &mut russh::server::Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }
    async fn pty_request(
        &mut self,
        channel: russh::ChannelId,
        _: &str,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: &[(russh::Pty, u32)],
        session: &mut russh::server::Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }
    async fn shell_request(
        &mut self,
        channel: russh::ChannelId,
        session: &mut russh::server::Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }
    async fn data(
        &mut self,
        channel: russh::ChannelId,
        data: &[u8],
        session: &mut russh::server::Session,
    ) -> Result<(), Self::Error> {
        session.data(channel, data.to_vec())?;
        Ok(())
    }
}
#[tokio::test]
async fn cloud_ssh_real_handshake_pins_before_login_and_opens_interactive_pty() {
    let key = russh::keys::decode_secret_key(
        include_str!("../tests/fixtures/fcm_test_private.pem"),
        None,
    )
    .unwrap();
    let fingerprint = key
        .public_key()
        .fingerprint(russh::keys::HashAlg::Sha256)
        .to_string();
    let config = Arc::new(russh::server::Config {
        keys: vec![key],
        auth_rejection_time: Duration::from_millis(1),
        ..Default::default()
    });
    let authenticated = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let count = authenticated.clone();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        loop {
            let (stream, _) = listener.accept().await.unwrap();
            let config = config.clone();
            let authenticated = count.clone();
            tokio::spawn(async move {
                if let Ok(session) =
                    russh::server::run_stream(config, stream, Echo { authenticated }).await
                {
                    let _ = session.await;
                }
            });
        }
    });
    let mut request = StartRequest {
        session_id: Uuid::new_v4().to_string(),
        host_id: Uuid::new_v4().to_string(),
        host_name: "fixture".into(),
        window_name: "one".into(),
        target_host: "127.0.0.1".into(),
        target_port: addr.port(),
        username: "tester".into(),
        fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".into(),
        password: Some("ephemeral".into()),
        private_key: None,
        passphrase: None,
        columns: 80,
        rows: 24,
    };
    assert!(
        timeout(Duration::from_secs(5), open_ssh(&request, addr.ip()))
            .await
            .unwrap()
            .is_err()
    );
    assert_eq!(
        authenticated.load(std::sync::atomic::Ordering::SeqCst),
        0,
        "pin must be checked before sending credentials"
    );
    request.fingerprint = fingerprint;
    let (ssh, mut channel) = timeout(Duration::from_secs(5), open_ssh(&request, addr.ip()))
        .await
        .unwrap()
        .unwrap();
    channel.data_bytes(b"real SSH PTY".to_vec()).await.unwrap();
    let output = timeout(Duration::from_secs(5), async {
        loop {
            if let Some(ChannelMsg::Data { data }) = channel.wait().await {
                return data;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(&output[..], b"real SSH PTY");
    ssh.disconnect(russh::Disconnect::ByApplication, "", "en")
        .await
        .unwrap();
    server.abort();
}

#[tokio::test]
async fn cloud_ssh_tickets_are_single_use_and_revoked_login_cannot_attach() {
    let world = World::with(|c| c.cloud_ssh_enabled = true).await;
    let owner = world.account("cloud-ticket@example.test").await;
    let vault = world.vault(&owner, &[]).await;
    let (host, _) = world.host(&vault).await;
    let (room, _rx) = room(&world, &owner, &vault, &host);
    let path = format!("/api/v1/vaults/{vault}/cloud-ssh/{}/ticket", room.id);
    let (_, response) = world
        .bearer(&owner, Method::POST, &path, Some(json!({})))
        .await;
    let token = response["ticket"].as_str().unwrap();
    let app = crate::router(world.state.clone()).await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    let (mut first, _) = connect_async(format!("ws://{addr}/cloud-ssh/v1/connect"))
        .await
        .unwrap();
    first
        .send(WsMessage::Text(token.to_owned().into()))
        .await
        .unwrap();
    assert_eq!(next(&mut first).await["type"], "snapshot");
    let (mut replay, _) = connect_async(format!("ws://{addr}/cloud-ssh/v1/connect"))
        .await
        .unwrap();
    replay
        .send(WsMessage::Text(token.to_owned().into()))
        .await
        .unwrap();
    assert!(!matches!(
        timeout(Duration::from_secs(3), replay.next()).await,
        Ok(Some(Ok(WsMessage::Text(_))))
    ));
    let (_, response) = world
        .bearer(&owner, Method::POST, &path, Some(json!({})))
        .await;
    sqlx::query("UPDATE sessions SET revoked_at=? WHERE user_id=?")
        .bind(crate::now_rfc3339())
        .bind(&owner.user_id)
        .execute(&world.state.db)
        .await
        .unwrap();
    let (mut revoked, _) = connect_async(format!("ws://{addr}/cloud-ssh/v1/connect"))
        .await
        .unwrap();
    revoked
        .send(WsMessage::Text(
            response["ticket"].as_str().unwrap().to_owned().into(),
        ))
        .await
        .unwrap();
    assert!(!matches!(
        timeout(Duration::from_secs(3), revoked.next()).await,
        Ok(Some(Ok(WsMessage::Text(_))))
    ));
    first
        .send(WsMessage::Text(
            json!({"type":"input","data":STANDARD.encode("forbidden")})
                .to_string()
                .into(),
        ))
        .await
        .unwrap();
    assert!(!matches!(
        timeout(Duration::from_secs(3), first.next()).await,
        Ok(Some(Ok(WsMessage::Text(_))))
    ));
    assert!(
        !*room.stop.borrow(),
        "revoking the initiating device must not end the account-owned cloud job"
    );
    server.abort();
    world.state.db.close().await;
}

#[tokio::test]
async fn cloud_ssh_actor_retains_real_pty_after_every_device_leaves() {
    let world = World::with(|c| c.cloud_ssh_enabled = true).await;
    let owner = world.account("cloud-pty@example.test").await;
    let vault = world.vault(&owner, &[]).await;
    let (host, _) = world.host(&vault).await;
    let (room, commands) = room(&world, &owner, &vault, &host);
    let key = russh::keys::decode_secret_key(
        include_str!("../tests/fixtures/fcm_test_private.pem"),
        None,
    )
    .unwrap();
    let fingerprint = key
        .public_key()
        .fingerprint(russh::keys::HashAlg::Sha256)
        .to_string();
    let config = Arc::new(russh::server::Config {
        keys: vec![key],
        ..Default::default()
    });
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let ssh_addr = listener.local_addr().unwrap();
    let peer = tokio::spawn(async move {
        let (stream, _) = listener.accept().await.unwrap();
        let ssh = russh::server::run_stream(
            config,
            stream,
            Echo {
                authenticated: Default::default(),
            },
        )
        .await
        .unwrap();
        let _ = ssh.await;
    });
    let request = StartRequest {
        session_id: room.id.clone(),
        host_id: host,
        host_name: "fixture".into(),
        window_name: "one".into(),
        target_host: "127.0.0.1".into(),
        target_port: ssh_addr.port(),
        username: "tester".into(),
        fingerprint,
        password: Some("ephemeral".into()),
        private_key: None,
        passphrase: None,
        columns: 80,
        rows: 24,
    };
    let (ssh, channel) = timeout(Duration::from_secs(5), open_ssh(&request, ssh_addr.ip()))
        .await
        .unwrap()
        .unwrap();
    let state = world.state.clone();
    let actor_room = room.clone();
    let stop = room.stop.subscribe();
    let actor = tokio::spawn(async move {
        run_ssh(&state, &actor_room, ssh, channel, commands, stop).await;
    });
    let app = crate::router(world.state.clone()).await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let web = tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    let mut first = attach(&world, &owner, &vault, &room, addr).await;
    assert_eq!(next(&mut first).await["type"], "snapshot");
    first
        .send(WsMessage::Text(
            json!({"type":"input","data":STANDARD.encode("before leaving\r\n")})
                .to_string()
                .into(),
        ))
        .await
        .unwrap();
    assert_eq!(next(&mut first).await["type"], "output");
    first.close(None).await.unwrap();
    let mut output = room.events.subscribe();
    room.commands
        .send(Command::Input(b"still running without devices".to_vec()))
        .await
        .unwrap();
    timeout(Duration::from_secs(3), output.recv())
        .await
        .unwrap()
        .unwrap();
    let mut restored = attach(&world, &owner, &vault, &room, addr).await;
    let snapshot = next(&mut restored).await;
    let data = STANDARD.decode(snapshot["data"].as_str().unwrap()).unwrap();
    assert!(String::from_utf8_lossy(&data).contains("still running without devices"));
    assert!(!actor.is_finished(), "detaching must not close SSH");
    let (status, _) = world
        .bearer(
            &owner,
            Method::DELETE,
            &format!("/api/v1/vaults/{vault}/cloud-ssh/{}", room.id),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(next(&mut restored).await["type"], "ended");
    timeout(Duration::from_secs(3), actor)
        .await
        .unwrap()
        .unwrap();
    web.abort();
    peer.abort();
    world.state.db.close().await;
}

#[test]
fn cloud_ssh_snapshot_restores_alt_screen_and_partial_sequences() {
    let mut screen = Screen {
        parser: vt100::Parser::new(24, 80, 100),
        pending: PendingSequence::default(),
        running: true,
        sequence: 0,
    };
    let data = b"shell\x1b[?1049happ\x1b[31";
    screen.pending.process(data);
    screen.parser.process(data);
    let mut restored = vt100::Parser::new(24, 80, 100);
    restored.process(&screen.snapshot_bytes());
    assert!(restored.screen().alternate_screen());
    restored.process(b"mred");
    assert!(restored.screen().contents().contains("red"));
    restored.process(b"\x1b[?1049l");
    assert_eq!(restored.screen().contents(), "shell");
    let mut unicode = Screen {
        parser: vt100::Parser::new(24, 80, 0),
        pending: PendingSequence::default(),
        running: true,
        sequence: 0,
    };
    let character = "云".as_bytes();
    unicode.pending.process(&character[..2]);
    unicode.parser.process(&character[..2]);
    let mut restored = vt100::Parser::new(24, 80, 0);
    restored.process(&unicode.snapshot_bytes());
    restored.process(&character[2..]);
    assert_eq!(restored.screen().contents(), "云");
}

// ---------------------------------------------------------------------------
// Joining another member's Server Sync session.
// ---------------------------------------------------------------------------

struct Shared {
    world: World,
    vault: String,
    /// An editor, not the Vault owner, so their role can be lowered.
    starter: Account,
    guest: Account,
    viewer: Account,
    stranger: Account,
    room: Arc<Room>,
    commands: mpsc::Receiver<Command>,
    addr: SocketAddr,
    server: tokio::task::JoinHandle<()>,
}
impl Drop for Shared {
    fn drop(&mut self) {
        self.server.abort();
    }
}

async fn shared() -> Shared {
    let world = World::with(|c| c.cloud_ssh_enabled = true).await;
    let owner = world.account("join-owner@example.test").await;
    let starter = world.account("join-starter@example.test").await;
    let guest = world.account("join-guest@example.test").await;
    let viewer = world.account("join-viewer@example.test").await;
    let stranger = world.account("join-stranger@example.test").await;
    let vault = world
        .vault(&owner, &[(&starter, "editor"), (&guest, "editor"), (&viewer, "viewer")])
        .await;
    let (host, _) = world.host(&vault).await;
    let (room, commands) = room(&world, &starter, &vault, &host);
    let app = crate::router(world.state.clone()).await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    Shared { world, vault, starter, guest, viewer, stranger, room, commands, addr, server }
}

impl Shared {
    fn path(&self, suffix: &str) -> String {
        format!("/api/v1/vaults/{}/cloud-ssh{suffix}", self.vault)
    }
    async fn call(&self, account: &Account, method: Method, suffix: &str, body: Option<Value>) -> (StatusCode, Value) {
        self.world.bearer(account, method, &self.path(suffix), body).await
    }
    async fn ticket(&self, account: &Account) -> (StatusCode, Value) {
        self.call(account, Method::POST, &format!("/{}/ticket", self.room.id), Some(json!({"collaboration": 1}))).await
    }
    async fn open(&self, ticket: &str) -> Ws {
        let (mut ws, _) = connect_async(format!("ws://{}/cloud-ssh/v1/connect", self.addr))
            .await
            .unwrap();
        ws.send(WsMessage::Text(ticket.to_owned().into())).await.unwrap();
        ws
    }
    /// An opted-in socket, past its snapshot and first participants frame.
    async fn enter(&self, account: &Account) -> Ws {
        let (status, value) = self.ticket(account).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        let mut ws = self.open(value["ticket"].as_str().unwrap()).await;
        assert_eq!(next(&mut ws).await["type"], "snapshot");
        let first = next(&mut ws).await;
        assert_eq!(first["type"], "participants", "{first}");
        assert_eq!(first["you"], json!(account.user_id));
        ws
    }
    async fn ask(&self, account: &Account) -> (StatusCode, Value) {
        self.call(account, Method::POST, &format!("/{}/join-requests", self.room.id), None).await
    }
    async fn status(&self, account: &Account, request: &str) -> (StatusCode, Value) {
        self.call(account, Method::GET, &format!("/{}/join-requests/{request}", self.room.id), None).await
    }
    /// Asks, has the starter answer on `starter`, and attaches the guest.
    async fn admit(&self, starter: &mut Ws, account: &Account) -> Ws {
        let (status, value) = self.ask(account).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        let request = value["request_id"].as_str().unwrap().to_owned();
        // Older frames may still be queued, so wait for this very request.
        until(starter, |f| pending(f, "join").as_deref() == Some(request.as_str())).await;
        say(starter, json!({"type": "decide", "request_id": request, "allow": true})).await;
        timeout(Duration::from_secs(3), async {
            while self.status(account, &request).await.1["status"] != "approved" {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .unwrap();
        let ws = self.enter(account).await;
        until(starter, |f| person(f, &account.user_id).is_some()).await;
        ws
    }
    /// Has `guest` ask for control and the starter grant it.
    async fn hand_over(&self, starter: &mut Ws, guest: &mut Ws, account: &Account) {
        say(guest, json!({"type": "request_control"})).await;
        let frame = until(starter, |f| pending(f, "control").is_some()).await;
        say(starter, json!({"type": "decide", "request_id": pending(&frame, "control").unwrap(), "allow": true})).await;
        until(starter, |f| f["controller"] == json!(account.user_id)).await;
        until(guest, |f| f["controller"] == json!(account.user_id)).await;
    }
    async fn typed(&mut self) -> Vec<u8> {
        match timeout(Duration::from_secs(3), self.commands.recv()).await.unwrap() {
            Some(Command::Input(bytes)) => bytes,
            _ => panic!("expected input"),
        }
    }
    async fn resized(&mut self) -> (u16, u16) {
        match timeout(Duration::from_secs(3), self.commands.recv()).await.unwrap() {
            Some(Command::Resize(columns, rows)) => (columns, rows),
            _ => panic!("expected resize"),
        }
    }
    async fn nothing_typed(&mut self) {
        assert!(
            timeout(Duration::from_millis(600), self.commands.recv()).await.is_err(),
            "nothing may reach the SSH channel"
        );
    }
    async fn actions(&self) -> Vec<String> {
        sqlx::query_scalar("SELECT action FROM cloud_audit_events WHERE scope_id=? ORDER BY event_id")
            .bind(&self.vault)
            .fetch_all(&self.world.state.db)
            .await
            .unwrap()
    }
    async fn sql(&self, sql: &str, user: &str) {
        sqlx::query(sql).bind(user).execute(&self.world.state.db).await.unwrap();
    }
}

async fn say(ws: &mut Ws, frame: Value) {
    ws.send(WsMessage::Text(frame.to_string().into())).await.unwrap();
}
fn key(text: &str) -> Value {
    json!({"type": "input", "data": STANDARD.encode(text)})
}
async fn until(ws: &mut Ws, wanted: impl Fn(&Value) -> bool) -> Value {
    timeout(Duration::from_secs(8), async {
        loop {
            let frame = next(ws).await;
            if wanted(&frame) {
                return frame;
            }
        }
    })
    .await
    .expect("expected frame did not arrive")
}
/// True once the server has hung up; frames still queued are skipped.
async fn closed(ws: &mut Ws) -> bool {
    timeout(Duration::from_secs(8), async {
        loop {
            match ws.next().await {
                Some(Ok(WsMessage::Text(_) | WsMessage::Ping(_))) => {}
                _ => return,
            }
        }
    })
    .await
    .is_ok()
}
fn pending(frame: &Value, kind: &str) -> Option<String> {
    frame["requests"]
        .as_array()?
        .iter()
        .find(|r| r["kind"] == kind)
        .map(|r| r["request_id"].as_str().unwrap().to_owned())
}
fn person(frame: &Value, user_id: &str) -> Option<Value> {
    frame["participants"]
        .as_array()?
        .iter()
        .find(|p| p["user_id"] == json!(user_id))
        .cloned()
}

#[tokio::test]
async fn joining_needs_membership_and_the_starters_live_consent() {
    let mut s = shared().await;
    let request_path = format!("/{}/join-requests", s.room.id);

    // Until the starter attaches a socket that can answer, nothing is offered.
    let (status, value) = s.call(&s.guest, Method::GET, "/joinable", None).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["sessions"], json!([]));
    assert_eq!(s.ask(&s.guest).await.0, StatusCode::NOT_FOUND);
    let mut starter = s.enter(&s.starter).await;

    let (_, value) = s.call(&s.viewer, Method::GET, "/joinable", None).await;
    let mut listed = value["sessions"][0].clone();
    assert!(listed["created_at"].take().is_string());
    assert_eq!(
        listed,
        json!({"session_id": s.room.id, "host_id": s.room.host_id,
            "starter_username": "join-starter@example.test", "created_at": null,
            "columns": 80, "rows": 24, "participants": 1})
    );
    let (_, value) = s.call(&s.starter, Method::GET, "/joinable", None).await;
    assert_eq!(value["sessions"], json!([]), "own rooms are not joinable");
    assert_eq!(s.ask(&s.starter).await.0, StatusCode::NOT_FOUND);

    for (method, suffix) in [
        (Method::GET, "/joinable".to_owned()),
        (Method::POST, request_path.clone()),
        (Method::POST, format!("/{}/ticket", s.room.id)),
    ] {
        let (status, _) = s.call(&s.stranger, method, &suffix, None).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{suffix}");
    }
    // Membership alone gives nothing, and the old routes stay private.
    for account in [&s.guest, &s.viewer] {
        assert_eq!(s.ticket(account).await.0, StatusCode::NOT_FOUND);
    }
    let (_, value) = s.call(&s.guest, Method::GET, "", None).await;
    assert_eq!(value["sessions"], json!([]));
    let (status, _) = s.call(&s.guest, Method::DELETE, &format!("/{}", s.room.id), None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // Pending: one per person, readable by the requester only.
    let (_, first) = s.ask(&s.guest).await;
    let request = first["request_id"].as_str().unwrap().to_owned();
    assert!(first["expires_at"].is_string());
    assert_eq!(s.ask(&s.guest).await.1, first);
    let frame = until(&mut starter, |f| pending(f, "join").is_some()).await;
    assert_eq!(
        frame["requests"],
        json!([{"request_id": request, "username": "join-guest@example.test", "kind": "join"}])
    );
    assert_eq!(s.status(&s.guest, &request).await.1, json!({"status": "pending"}));
    assert_eq!(s.status(&s.viewer, &request).await.0, StatusCode::NOT_FOUND);
    assert_eq!(s.ticket(&s.guest).await.0, StatusCode::NOT_FOUND);

    // Denied: nothing, and asking again at once is refused.
    say(&mut starter, json!({"type": "decide", "request_id": request, "allow": false})).await;
    until(&mut starter, |f| f["type"] == "participants" && pending(f, "join").is_none()).await;
    assert_eq!(s.status(&s.guest, &request).await.1, json!({"status": "denied"}));
    assert_eq!(s.ticket(&s.guest).await.0, StatusCode::NOT_FOUND);
    assert_eq!(s.ask(&s.guest).await.0, StatusCode::TOO_MANY_REQUESTS);
    // Withdrawing the refused request does not clear the way.
    let refused = format!("{request_path}/{request}");
    assert_eq!(s.call(&s.guest, Method::DELETE, &refused, None).await.0, StatusCode::OK);
    assert_eq!(s.ask(&s.guest).await.0, StatusCode::TOO_MANY_REQUESTS);

    // Expired: a late "allow" does nothing.
    let (_, value) = s.ask(&s.viewer).await;
    let late = value["request_id"].as_str().unwrap().to_owned();
    until(&mut starter, |f| pending(f, "join").as_deref() == Some(late.as_str())).await;
    s.room.collab.lock().unwrap().requests.get_mut(&late).unwrap().expires =
        Instant::now() - Duration::from_secs(1);
    assert_eq!(s.status(&s.viewer, &late).await.1, json!({"status": "expired"}));
    say(&mut starter, json!({"type": "decide", "request_id": late, "allow": true})).await;
    say(&mut starter, key("sync")).await;
    assert_eq!(s.typed().await, b"sync");
    assert_eq!(s.ticket(&s.viewer).await.0, StatusCode::NOT_FOUND);
    until(&mut starter, |f| f["type"] == "participants" && pending(f, "join").is_none()).await;

    // Withdrawn: the record is gone and a late "allow" does nothing.
    let (_, value) = s.ask(&s.viewer).await;
    let gone = value["request_id"].as_str().unwrap().to_owned();
    let suffix = format!("{request_path}/{gone}");
    assert_eq!(s.call(&s.guest, Method::DELETE, &suffix, None).await.0, StatusCode::NOT_FOUND);
    assert_eq!(s.call(&s.viewer, Method::DELETE, &suffix, None).await.0, StatusCode::OK);
    assert_eq!(s.status(&s.viewer, &gone).await.0, StatusCode::NOT_FOUND);
    say(&mut starter, json!({"type": "decide", "request_id": gone, "allow": true})).await;
    assert_eq!(s.ticket(&s.viewer).await.0, StatusCode::NOT_FOUND);

    // Approved: a ticket, and a guest never sees who else is asking.
    let mut guest = s.admit(&mut starter, &s.viewer).await;
    let (_, value) = s.ask(&s.guest).await;
    assert_eq!(value["error"]["code"], "CLOUD_SSH_BUSY");
    s.room.publish(b"shown to both");
    assert_eq!(until(&mut guest, |f| f["type"] == "output").await, until(&mut starter, |f| f["type"] == "output").await);
    let (_, value) = s.call(&s.guest, Method::GET, "/joinable", None).await;
    assert_eq!(value["sessions"][0]["participants"], 2);
    let (_, list) = s.call(&s.starter, Method::GET, "", None).await;
    assert_eq!(list["sessions"][0]["attached_devices"], 1, "guests are not the starter's devices");
    assert_eq!(s.actions().await, ["cloud_ssh.join_denied", "cloud_ssh.join_approved"]);
}

#[tokio::test]
async fn one_controller_types_and_the_starter_takes_over_by_typing() {
    let mut s = shared().await;
    let mut starter = s.enter(&s.starter).await;
    let guest_account = s.world.sign_in(&s.guest.user_id, &s.guest.device_id, s.guest.signing.clone()).await;
    let mut guest = s.admit(&mut starter, &guest_account).await;

    // Without control nothing a guest sends reaches the channel, and frames
    // reserved to the starter change nothing.
    for frame in [
        key("forbidden"),
        json!({"type": "input", "automatic": true, "data": STANDARD.encode("forbidden")}),
        json!({"type": "resize", "columns": 40, "rows": 10}),
        json!({"type": "take_control"}),
        json!({"type": "remove", "user_id": s.starter.user_id}),
        json!({"type": "remove", "user_id": s.viewer.user_id}),
    ] {
        say(&mut guest, frame).await;
    }
    s.nothing_typed().await;
    say(&mut guest, json!({"type": "request_control"})).await;
    let frame = until(&mut starter, |f| pending(f, "control").is_some()).await;
    assert_eq!(frame["controller"], json!(s.starter.user_id));
    let request = pending(&frame, "control").unwrap();
    // A guest cannot answer their own request.
    say(&mut guest, json!({"type": "decide", "request_id": request, "allow": true})).await;
    say(&mut guest, key("forbidden")).await;
    s.nothing_typed().await;

    say(&mut starter, json!({"type": "decide", "request_id": request, "allow": true})).await;
    until(&mut guest, |f| f["controller"] == json!(s.guest.user_id)).await;
    say(&mut guest, key("guest types")).await;
    assert_eq!(s.typed().await, b"guest types");
    say(&mut guest, json!({"type": "resize", "columns": 40, "rows": 10})).await;
    assert_eq!(s.resized().await, (40, 10));
    say(&mut starter, json!({"type": "resize", "columns": 100, "rows": 30})).await;
    say(&mut guest, json!({"type": "input", "automatic": true, "data": STANDARD.encode("guest reply")})).await;
    s.nothing_typed().await;
    // The starter's emulator still answers the terminal, without taking over.
    say(&mut starter, json!({"type": "input", "automatic": true, "data": STANDARD.encode("starter reply")})).await;
    assert_eq!(s.typed().await, b"starter reply");
    say(&mut guest, key("still mine")).await;
    assert_eq!(s.typed().await, b"still mine");

    // Typing takes control back at once.
    say(&mut starter, key("starter types")).await;
    assert_eq!(s.typed().await, b"starter types");
    until(&mut guest, |f| f["controller"] == json!(s.starter.user_id)).await;
    say(&mut guest, key("forbidden")).await;
    s.nothing_typed().await;
    say(&mut starter, json!({"type": "resize", "columns": 100, "rows": 30})).await;
    assert_eq!(s.resized().await, (100, 30));

    // Releasing and the starter's own take_control.
    s.hand_over(&mut starter, &mut guest, &guest_account).await;
    say(&mut guest, json!({"type": "release_control"})).await;
    until(&mut guest, |f| f["controller"] == json!(s.starter.user_id)).await;
    s.hand_over(&mut starter, &mut guest, &guest_account).await;
    say(&mut starter, json!({"type": "take_control"})).await;
    until(&mut guest, |f| f["controller"] == json!(s.starter.user_id)).await;

    // Removal: told, hung up, and every way back closed.
    let (_, spare) = s.ticket(&guest_account).await;
    say(&mut starter, json!({"type": "remove", "user_id": s.guest.user_id})).await;
    until(&mut guest, |f| f["type"] == "removed").await;
    assert!(closed(&mut guest).await);
    let mut again = s.open(spare["ticket"].as_str().unwrap()).await;
    assert!(closed(&mut again).await);
    assert_eq!(s.ticket(&guest_account).await.0, StatusCode::NOT_FOUND);
    until(&mut starter, |f| f["type"] == "participants" && person(f, &s.guest.user_id).is_none()).await;
    s.room.publish(b"after removal");
    until(&mut starter, |f| f["type"] == "output").await;
    s.nothing_typed().await;

    let actions = s.actions().await;
    for action in ["cloud_ssh.join_approved", "cloud_ssh.control_changed", "cloud_ssh.removed"] {
        assert!(actions.iter().any(|a| a == action), "{action}");
    }
    let rows: Vec<(Option<String>, String, String)> = sqlx::query_as(
        "SELECT actor_user_id,detail,connection_id FROM cloud_audit_events WHERE scope_id=?",
    )
    .bind(&s.vault)
    .fetch_all(&s.world.state.db)
    .await
    .unwrap();
    for (actor, detail, session) in rows {
        assert!(actor.is_some());
        assert!(detail.strip_prefix("user_id=").is_some_and(crate::is_canonical_uuid), "{detail}");
        assert_eq!(session, s.room.id);
    }
}

#[tokio::test]
async fn viewers_only_watch_and_losing_rights_takes_them_away() {
    let mut s = shared().await;
    let mut starter = s.enter(&s.starter).await;
    let mut viewer = s.admit(&mut starter, &s.viewer).await;
    say(&mut viewer, json!({"type": "request_control"})).await;
    say(&mut viewer, key("forbidden")).await;
    say(&mut viewer, json!({"type": "resize", "columns": 40, "rows": 10})).await;
    s.nothing_typed().await;
    {
        let collab = s.room.collab.lock().unwrap();
        assert!(collab.pending().is_empty());
        let frame: Value = serde_json::from_str(&collab.frame(&s.starter.user_id, &s.starter.user_id)).unwrap();
        assert_eq!(person(&frame, &s.viewer.user_id).unwrap()["can_control"], false);
    }

    // Demoted while typing: control returns and the next key is dropped.
    let guest_account = s.world.sign_in(&s.guest.user_id, &s.guest.device_id, s.guest.signing.clone()).await;
    let mut guest = s.admit(&mut starter, &guest_account).await;
    s.hand_over(&mut starter, &mut guest, &guest_account).await;
    s.sql("INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) SELECT vault_id,user_id,'viewer',0 FROM vault_members WHERE user_id=?", &s.guest.user_id).await;
    say(&mut guest, key("forbidden")).await;
    s.nothing_typed().await;
    let frame = until(&mut guest, |f| f["controller"] == json!(s.starter.user_id)).await;
    assert_eq!(person(&frame, &s.guest.user_id).unwrap()["can_control"], false);
    say(&mut guest, json!({"type": "request_control"})).await;
    s.nothing_typed().await;
    assert!(s.room.collab.lock().unwrap().pending().is_empty());

    // Restricted to nothing: removed without anybody sending a key.
    s.sql("UPDATE cloud_member_restrictions SET max_role='none' WHERE user_id=?", &s.guest.user_id).await;
    until(&mut guest, |f| f["type"] == "removed").await;
    assert!(closed(&mut guest).await);
    for suffix in ["/joinable".to_owned(), format!("/{}/join-requests", s.room.id), format!("/{}/ticket", s.room.id)] {
        let method = if suffix == "/joinable" { Method::GET } else { Method::POST };
        let (status, _) = s.call(&guest_account, method, &suffix, None).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{suffix}");
    }

    // A removed member is cut off, and coming back does not restore approval.
    s.sql("UPDATE vault_members SET state='revoked' WHERE user_id=?", &s.viewer.user_id).await;
    until(&mut viewer, |f| f["type"] == "removed").await;
    assert!(closed(&mut viewer).await);
    assert_eq!(s.ticket(&s.viewer).await.0, StatusCode::NOT_FOUND);
    assert_eq!(s.ask(&s.viewer).await.0, StatusCode::NOT_FOUND);
    s.sql("UPDATE vault_members SET state='active' WHERE user_id=?", &s.viewer.user_id).await;
    assert_eq!(s.ticket(&s.viewer).await.0, StatusCode::NOT_FOUND);
    assert!(!*s.room.stop.borrow());
}

#[tokio::test]
async fn leaving_keeps_the_room_and_returns_control_and_tickets_are_bound() {
    let mut s = shared().await;
    let mut starter = s.enter(&s.starter).await;
    let mut guest = s.admit(&mut starter, &s.guest).await;
    s.hand_over(&mut starter, &mut guest, &s.guest).await;
    guest.close(None).await.unwrap();
    until(&mut starter, |f| f["controller"] == json!(s.starter.user_id) && person(f, &s.guest.user_id).is_none()).await;
    assert!(s.actions().await.iter().any(|a| a == "cloud_ssh.left"));

    // The ticket is the guest's and works once.
    let (_, value) = s.ticket(&s.guest).await;
    let token = value["ticket"].as_str().unwrap();
    let mut back = s.open(token).await;
    assert_eq!(next(&mut back).await["type"], "snapshot");
    assert_eq!(next(&mut back).await["you"], json!(s.guest.user_id));
    let mut replay = s.open(token).await;
    assert!(closed(&mut replay).await);
    say(&mut back, key("forbidden")).await;
    s.nothing_typed().await;

    // Two sockets per guest; the starter's device slots are untouched.
    let mut second = s.enter(&s.guest).await;
    let (_, value) = s.ticket(&s.guest).await;
    let mut third = s.open(value["ticket"].as_str().unwrap()).await;
    assert!(closed(&mut third).await);
    assert_eq!(s.room.attachments.available_permits(), 7);

    // The starter closing their device ends nothing for the guest.
    starter.close(None).await.unwrap();
    tokio::time::sleep(Duration::from_millis(300)).await;
    s.room.publish(b"still here");
    assert_eq!(until(&mut back, |f| f["type"] == "output").await["sequence"], 1);
    assert!(!*s.room.stop.borrow());

    // A guest who signs out is disconnected; an approval left unused lapses.
    s.sql("UPDATE sessions SET revoked_at='2026-01-01T00:00:00Z' WHERE user_id=?", &s.guest.user_id).await;
    assert!(closed(&mut back).await);
    assert!(closed(&mut second).await);
    timeout(Duration::from_secs(3), async {
        while s.room.collab.lock().unwrap().guests[&s.guest.user_id].sockets > 0 {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    s.room.collab.lock().unwrap().guests.get_mut(&s.guest.user_id).unwrap().idle_since =
        Instant::now() - RECONNECT_GRACE - Duration::from_secs(1);
    s.room.collab.lock().unwrap().prune();
    assert!(s.room.collab.lock().unwrap().guests.is_empty());
}

#[tokio::test]
async fn the_room_ends_when_the_starter_loses_write_access() {
    let mut s = shared().await;
    let mut starter = s.enter(&s.starter).await;
    let mut guest = s.admit(&mut starter, &s.guest).await;
    s.hand_over(&mut starter, &mut guest, &s.guest).await;
    starter.close(None).await.unwrap();
    let (_, value) = s.ticket(&s.guest).await;
    s.sql("UPDATE vault_members SET role='viewer' WHERE user_id=?", &s.starter.user_id).await;
    // The guest may not type under a login that no longer may write.
    say(&mut guest, key("forbidden")).await;
    until(&mut guest, |f| f["type"] == "ended").await;
    assert!(*s.room.stop.borrow());
    let mut late = s.open(value["ticket"].as_str().unwrap()).await;
    assert!(closed(&mut late).await);
    assert_eq!(s.ticket(&s.guest).await.0, StatusCode::NOT_FOUND);
    s.nothing_typed().await;
}

#[tokio::test]
async fn the_running_session_ends_for_a_disabled_starter_with_no_socket() {
    let world = World::with(|c| c.cloud_ssh_enabled = true).await;
    let starter = world.account("gone@example.test").await;
    let vault = world.vault(&starter, &[]).await;
    let (host, _) = world.host(&vault).await;
    let (room, commands) = room(&world, &starter, &vault, &host);
    let key = russh::keys::decode_secret_key(include_str!("../tests/fixtures/fcm_test_private.pem"), None).unwrap();
    let fingerprint = key.public_key().fingerprint(russh::keys::HashAlg::Sha256).to_string();
    let config = Arc::new(russh::server::Config { keys: vec![key], ..Default::default() });
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let peer = tokio::spawn(async move {
        let (stream, _) = listener.accept().await.unwrap();
        let ssh = russh::server::run_stream(config, stream, Echo { authenticated: Default::default() })
            .await
            .unwrap();
        let _ = ssh.await;
    });
    let request = StartRequest {
        session_id: room.id.clone(),
        host_id: host,
        host_name: "fixture".into(),
        window_name: "one".into(),
        target_host: "127.0.0.1".into(),
        target_port: addr.port(),
        username: "tester".into(),
        fingerprint,
        password: Some("ephemeral".into()),
        private_key: None,
        passphrase: None,
        columns: 80,
        rows: 24,
    };
    let (ssh, channel) = timeout(Duration::from_secs(5), open_ssh(&request, addr.ip())).await.unwrap().unwrap();
    let state = world.state.clone();
    let actor_room = room.clone();
    let stop = room.stop.subscribe();
    let actor = tokio::spawn(async move {
        run_ssh(&state, &actor_room, ssh, channel, commands, stop).await;
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!actor.is_finished());
    sqlx::query("UPDATE users SET status='disabled' WHERE user_id=?")
        .bind(&starter.user_id)
        .execute(&world.state.db)
        .await
        .unwrap();
    timeout(Duration::from_secs(6), actor).await.unwrap().unwrap();
    peer.abort();
    world.state.db.close().await;
}

#[tokio::test]
async fn clients_that_did_not_opt_in_receive_what_they_always_did() {
    let mut s = shared().await;
    // Two starter devices: an older one and one that handles collaboration.
    let mut old = attach(&s.world, &s.starter, &s.vault, &s.room, s.addr).await;
    assert_eq!(next(&mut old).await["type"], "snapshot");
    assert_eq!(s.ask(&s.guest).await.0, StatusCode::NOT_FOUND, "an older client cannot answer");
    let mut new = s.enter(&s.starter).await;
    let mut guest = s.admit(&mut new, &s.guest).await;
    s.hand_over(&mut new, &mut guest, &s.guest).await;
    // Typing on the older device takes control back.
    say(&mut old, key("old device")).await;
    assert_eq!(s.typed().await, b"old device");
    until(&mut guest, |f| f["controller"] == json!(s.starter.user_id)).await;
    s.room.publish(b"output");
    assert_eq!(next(&mut old).await["type"], "output", "no new frame types");
    for frame in [json!({"type": "take_control"}), json!({"type": "remove", "user_id": s.guest.user_id})] {
        let mut old = attach(&s.world, &s.starter, &s.vault, &s.room, s.addr).await;
        assert_eq!(next(&mut old).await["type"], "snapshot");
        say(&mut old, frame).await;
        assert!(closed(&mut old).await, "unknown to it, as before");
    }
    // A guest's socket opts in whatever it asked for.
    let (status, value) = s.call(&s.guest, Method::POST, &format!("/{}/ticket", s.room.id), Some(json!({}))).await;
    assert_eq!(status, StatusCode::OK);
    let mut plain = s.open(value["ticket"].as_str().unwrap()).await;
    assert_eq!(next(&mut plain).await["type"], "snapshot");
    assert_eq!(next(&mut plain).await["type"], "participants");
    let (status, _) = s.call(&s.starter, Method::POST, &format!("/{}/ticket", s.room.id), Some(json!({"collaboration": 2}))).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn joining_is_advertised_with_cloud_ssh_and_closed_without_it() {
    for on in [true, false] {
        let world = World::with(|c| c.cloud_ssh_enabled = on).await;
        let owner = world.account("caps@example.test").await;
        let vault = world.vault(&owner, &[]).await;
        let (_, info) = world.bearer(&owner, Method::GET, "/api/v1/instance", None).await;
        assert_eq!(info["capabilities"].as_array().unwrap().contains(&json!("cloud_ssh_join_v1")), on);
        let (status, _) = world.bearer(&owner, Method::GET, &format!("/api/v1/vaults/{vault}/cloud-ssh/joinable"), None).await;
        assert_eq!(status, if on { StatusCode::OK } else { StatusCode::SERVICE_UNAVAILABLE });
        world.state.db.close().await;
    }
    let id = Uuid::new_v4();
    for (method, suffix) in [
        (Method::GET, "cloud-ssh/joinable".to_owned()),
        (Method::POST, format!("cloud-ssh/{id}/join-requests")),
        (Method::GET, format!("cloud-ssh/{id}/join-requests/{id}")),
        (Method::DELETE, format!("cloud-ssh/{id}/join-requests/{id}")),
    ] {
        assert!(!crate::pg_sync_route_is_supported(&method, &format!("/api/v1/vaults/{id}/{suffix}")), "{suffix}");
    }
}
