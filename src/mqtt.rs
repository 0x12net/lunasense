//! Publish only MQTT client, MQTT 5 with fallback to 3.1.1.
//!
//! The connection runs in its own task: messages are queued with
//! `Client::try_publish`, which never blocks the caller.

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use log::*;
use rustls::pki_types::ServerName;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, ReadHalf, WriteHalf};
use tokio::net::TcpStream;
use tokio::sync::{Notify, mpsc};
use tokio::task::JoinHandle;
use tokio::time::{Instant, interval_at, sleep_until, timeout};
use tokio_rustls::TlsConnector;

use crate::configuration::MqttVersion;
use crate::message::Message;
use crate::mqtt_packet::{self as packet, Incoming, Protocol};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const RECONNECT_DELAY: Duration = Duration::from_secs(5);
/// Time given to the broker to acknowledge the last messages on shutdown.
const DISCONNECT_TIMEOUT: Duration = Duration::from_secs(2);
/// Messages waiting for their PUBACK: a copy of each is kept to resend it,
/// a broker reading but never acknowledging must not fill the memory.
const MAX_UNACKED: usize = 100;
/// A broker that does not read what is sent is considered gone: without
/// this limit the client would wait forever and never send its pings.
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);

pub struct Options {
    pub host: String,
    pub port: u16,
    pub client_id: String,
    pub username: Option<String>,
    pub password: Option<String>,
    /// Published by the broker when the connection is lost.
    pub will: Message,
    /// MQTT 5 only: seconds the broker waits for a reconnection before
    /// publishing the will, so a short network glitch is not reported.
    pub will_delay: u32,
    pub version: MqttVersion,
    pub tls: Option<Arc<rustls::ClientConfig>>,
    pub keep_alive: u16,
}

#[derive(Default)]
pub struct State {
    /// The broker accepted the connection and it has not failed since.
    pub online: AtomicBool,
    /// Set on every new connection, cleared by the user of the client.
    pub connected: AtomicBool,
    /// Wakes up the user of the client on every new connection.
    pub connected_notify: Notify,
    stopping: AtomicBool,
}

enum Request {
    Publish(Message),
    Disconnect,
}

pub struct Client {
    requests: mpsc::Sender<Request>,
    pub state: Arc<State>,
}

impl Client {
    /// Queues a message, returns false if the queue is full.
    pub fn try_publish(&self, message: Message) -> bool {
        self.requests.try_send(Request::Publish(message)).is_ok()
    }

    /// Sends the queued messages, then disconnects and stops the task.
    pub fn disconnect(&self) {
        self.state.stopping.store(true, Ordering::Relaxed);
        if self.requests.try_send(Request::Disconnect).is_err() {
            warn!("Cannot queue the MQTT disconnection");
        }
    }
}

/// Starts the connection task, `capacity` is the size of the message queue.
pub fn start(options: Options, capacity: usize) -> (Client, JoinHandle<()>) {
    let (requests, receiver) = mpsc::channel(capacity);
    let state = Arc::new(State::default());

    let task = tokio::spawn(Connection::new(options, receiver, state.clone()).run());

    (Client { requests, state }, task)
}

trait Io: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Io for T {}

enum ConnectError {
    /// The broker does not support the requested protocol version.
    UnsupportedVersion,
    Failed(String),
}

impl From<String> for ConnectError {
    fn from(error: String) -> Self {
        ConnectError::Failed(error)
    }
}

impl From<std::io::Error> for ConnectError {
    fn from(error: std::io::Error) -> Self {
        ConnectError::Failed(error.to_string())
    }
}

/// QoS 1 message waiting for its PUBACK.
struct Unacked {
    topic: String,
    packet: Vec<u8>,
}

/// Limits set by the broker in its CONNACK.
struct Limits {
    keep_alive: u16,
    receive_maximum: usize,
    qos: u8,
    retain: bool,
    maximum_packet_size: Option<usize>,
}

struct Session {
    reader: ReadHalf<Box<dyn Io>>,
    writer: WriteHalf<Box<dyn Io>>,
    buffer: Vec<u8>,
    limits: Limits,
}

/// Why a session ended.
enum End {
    /// Disconnected on request: the task stops.
    Requested,
    Lost(String),
}

struct Connection {
    options: Options,
    requests: mpsc::Receiver<Request>,
    state: Arc<State>,
    protocol: Protocol,
    /// QoS 1 messages not acknowledged yet, resent if the session is resumed.
    unacked: HashMap<u16, Unacked>,
    last_packet_id: u16,
    /// Whether a session may exist on the broker.
    session: bool,
    warned_retain: bool,
}

impl Connection {
    fn new(options: Options, requests: mpsc::Receiver<Request>, state: Arc<State>) -> Connection {
        let protocol = match options.version {
            MqttVersion::Auto | MqttVersion::V5 => Protocol::V5,
            MqttVersion::V311 => Protocol::V311,
        };

        Connection {
            options,
            requests,
            state,
            protocol,
            unacked: HashMap::new(),
            last_packet_id: 0,
            session: false,
            warned_retain: false,
        }
    }

    fn stopping(&self) -> bool {
        self.state.stopping.load(Ordering::Relaxed)
    }

    async fn run(mut self) {
        loop {
            if self.stopping() {
                return;
            }

            match self.connect().await {
                Ok(mut session) => {
                    info!("Connected to MQTT broker ({})", self.protocol);
                    self.state.online.store(true, Ordering::Relaxed);
                    self.state.connected.store(true, Ordering::Relaxed);
                    self.state.connected_notify.notify_one();

                    let end = self.serve(&mut session).await;
                    self.state.online.store(false, Ordering::Relaxed);

                    match end {
                        End::Requested => return,
                        End::Lost(error) => {
                            error!(
                                "MQTT connection lost: {error}, reconnecting in {RECONNECT_DELAY:?}"
                            )
                        }
                    }
                }
                Err(ConnectError::UnsupportedVersion)
                    if self.options.version == MqttVersion::Auto
                        && self.protocol == Protocol::V5 =>
                {
                    warn!("The MQTT broker does not support MQTT 5, using MQTT 3.1.1");
                    self.protocol = Protocol::V311;
                    self.session = false;
                    continue;
                }
                Err(ConnectError::UnsupportedVersion) => {
                    error!(
                        "MQTT connection refused: the broker does not support {}, retrying in {RECONNECT_DELAY:?}",
                        self.protocol
                    )
                }
                Err(ConnectError::Failed(error)) => {
                    error!("MQTT connection error: {error}, retrying in {RECONNECT_DELAY:?}")
                }
            }

            if self.wait_reconnect().await {
                return;
            }
        }
    }

    /// Waits before reconnecting. Messages queued meanwhile would be stale,
    /// they are dropped. Returns true if a disconnection was requested.
    async fn wait_reconnect(&mut self) -> bool {
        let deadline = Instant::now() + RECONNECT_DELAY;
        loop {
            tokio::select! {
                _ = sleep_until(deadline) => return false,
                request = self.requests.recv() => match request {
                    Some(Request::Publish(_)) => {}
                    Some(Request::Disconnect) | None => return true,
                },
            }
        }
    }

    async fn connect(&mut self) -> Result<Session, ConnectError> {
        match timeout(CONNECT_TIMEOUT, self.handshake()).await {
            Ok(result) => result,
            Err(_) => Err(ConnectError::Failed(format!(
                "no answer from {}:{} in {CONNECT_TIMEOUT:?}",
                self.options.host, self.options.port
            ))),
        }
    }

    async fn handshake(&mut self) -> Result<Session, ConnectError> {
        let options = &self.options;
        let tcp = TcpStream::connect((options.host.as_str(), options.port)).await?;
        tcp.set_nodelay(true)?;

        let stream: Box<dyn Io> = match &options.tls {
            Some(config) => {
                let name = ServerName::try_from(options.host.clone())
                    .map_err(|_| format!("invalid broker name '{}'", options.host))?;
                let tls = TlsConnector::from(config.clone())
                    .connect(name, tcp)
                    .await
                    .map_err(|error| format!("TLS: {error}"))?;
                Box::new(tls)
            }
            None => Box::new(tcp),
        };
        let (reader, mut writer) = tokio::io::split(stream);

        let v5 = self.protocol == Protocol::V5;
        let connect = packet::connect(&packet::Connect {
            protocol: self.protocol,
            client_id: &options.client_id,
            keep_alive: options.keep_alive,
            username: options.username.as_deref(),
            password: options.password.as_deref(),
            will: Some(packet::Will {
                topic: &options.will.topic,
                payload: options.will.value.as_bytes(),
                retain: options.will.retain,
                delay: options.will_delay,
            }),
            // MQTT 5 resumes the session, so that the will delay applies to
            // short disconnections. 3.1.1 has no will delay.
            clean_start: !(v5 && self.session),
            session_expiry: if v5 { options.will_delay } else { 0 },
        })?;
        writer.write_all(&connect).await?;
        writer.flush().await?;

        let mut session = Session {
            reader,
            writer,
            buffer: Vec::new(),
            limits: Limits {
                keep_alive: options.keep_alive,
                receive_maximum: MAX_UNACKED,
                qos: 1,
                retain: true,
                maximum_packet_size: None,
            },
        };

        let Incoming::ConnAck {
            session_present,
            code,
            properties,
        } = session.read_packet(self.protocol).await?
        else {
            return Err(ConnectError::Failed(String::from(
                "protocol error: the first packet from the broker is not a CONNACK",
            )));
        };

        if code != 0 {
            return Err(match (self.protocol, code) {
                // A 3.1.1 broker answers with its own "unacceptable protocol version".
                (Protocol::V5, 0x01 | 0x84) => ConnectError::UnsupportedVersion,
                (Protocol::V5, code) => ConnectError::Failed(format!(
                    "connection refused: {}{}",
                    packet::reason_name(code),
                    properties
                        .reason_string
                        .map(|reason| format!(" ({reason})"))
                        .unwrap_or_default()
                )),
                (Protocol::V311, code) => ConnectError::Failed(format!(
                    "connection refused: {}",
                    packet::connack_v311_name(code)
                )),
            });
        }

        let limits = &mut session.limits;
        if let Some(keep_alive) = properties.server_keep_alive {
            limits.keep_alive = keep_alive;
        }
        if let Some(receive_maximum) = properties.receive_maximum {
            limits.receive_maximum = MAX_UNACKED.min(receive_maximum.into());
        }
        if let Some(qos) = properties.maximum_qos {
            limits.qos = qos.min(1);
        }
        if let Some(retain) = properties.retain_available {
            limits.retain = retain;
        }
        limits.maximum_packet_size = properties
            .maximum_packet_size
            .and_then(|size| usize::try_from(size).ok());

        self.session = v5;
        if session_present {
            self.resend(&mut session).await?;
        } else {
            self.unacked.clear();
        }

        Ok(session)
    }

    /// Resends the unacknowledged messages of a resumed session.
    async fn resend(&mut self, session: &mut Session) -> Result<(), String> {
        for unacked in self.unacked.values_mut() {
            unacked.packet[0] |= 0x08; // DUP
            session.write(&unacked.packet).await?;
        }
        if !self.unacked.is_empty() {
            debug!("{} unacknowledged MQTT messages resent", self.unacked.len());
        }
        Ok(())
    }

    fn next_packet_id(&mut self) -> u16 {
        loop {
            self.last_packet_id = self.last_packet_id.checked_add(1).unwrap_or(1);
            if !self.unacked.contains_key(&self.last_packet_id) {
                return self.last_packet_id;
            }
        }
    }

    async fn publish(&mut self, session: &mut Session, message: Message) -> Result<(), String> {
        let qos = session.limits.qos;
        let retain = message.retain && session.limits.retain;

        if message.retain && !retain && !self.warned_retain {
            warn!("The MQTT broker does not support retained messages");
            self.warned_retain = true;
        }

        let packet_id = if qos > 0 { self.next_packet_id() } else { 0 };
        let packet = match packet::publish(
            self.protocol,
            &packet::Publish {
                topic: &message.topic,
                payload: message.value.as_bytes(),
                qos,
                retain,
                packet_id,
                message_expiry: message.expiry,
            },
        ) {
            Ok(packet) => packet,
            Err(error) => {
                warn!("MQTT message for {} dropped: {error}", message.topic);
                return Ok(());
            }
        };

        if session
            .limits
            .maximum_packet_size
            .is_some_and(|size| packet.len() > size)
        {
            warn!(
                "MQTT message for {} dropped: larger than the broker maximum packet size",
                message.topic
            );
            return Ok(());
        }

        debug!("Publishing {:?}", message);
        session.write(&packet).await?;

        if qos > 0 {
            self.unacked.insert(
                packet_id,
                Unacked {
                    topic: message.topic,
                    packet,
                },
            );
        }
        Ok(())
    }

    /// Handles a packet of the broker, an error ends the session.
    fn received(&mut self, packet: Incoming, waiting_pong: &mut bool) -> Result<(), String> {
        match packet {
            Incoming::PubAck {
                packet_id,
                reason,
                reason_string,
            } => {
                let unacked = self.unacked.remove(&packet_id);
                // Reason codes below 0x80 are successes.
                if reason >= 0x80 {
                    warn!(
                        "The MQTT broker refused the message for {}: {}{}",
                        unacked.map(|unacked| unacked.topic).unwrap_or_default(),
                        packet::reason_name(reason),
                        reason_string
                            .map(|reason| format!(" ({reason})"))
                            .unwrap_or_default()
                    );
                }
            }
            Incoming::PingResp => *waiting_pong = false,
            Incoming::Disconnect {
                reason,
                reason_string,
            } => {
                return Err(format!(
                    "disconnected by the broker: {}{}",
                    packet::reason_name(reason),
                    reason_string
                        .map(|reason| format!(" ({reason})"))
                        .unwrap_or_default()
                ));
            }
            Incoming::ConnAck { .. } => {
                return Err(String::from("protocol error: unexpected CONNACK"));
            }
            Incoming::Other(packet_type) => {
                debug!("Ignoring unexpected MQTT packet of type {packet_type}");
            }
        }
        Ok(())
    }

    async fn serve(&mut self, session: &mut Session) -> End {
        match self.serve_session(session).await {
            Ok(()) => End::Requested,
            Err(error) => End::Lost(error),
        }
    }

    async fn serve_session(&mut self, session: &mut Session) -> Result<(), String> {
        let keep_alive = Duration::from_secs(session.limits.keep_alive.into());
        // A keep alive of 0 disables the pings: one a day is harmless.
        let ping_period = if keep_alive.is_zero() {
            Duration::from_secs(24 * 60 * 60)
        } else {
            keep_alive
        };
        let mut ping = interval_at(Instant::now() + ping_period, ping_period);
        let mut waiting_pong = false;
        let mut disconnect_deadline: Option<Instant> = None;
        let mut chunk = [0; 4096];

        loop {
            let can_send = disconnect_deadline.is_none()
                && self.unacked.len() < session.limits.receive_maximum;

            tokio::select! {
                read = session.reader.read(&mut chunk) => {
                    let read = read.map_err(|error| error.to_string())?;
                    if read == 0 {
                        return Err(String::from("connection closed by the broker"));
                    }
                    session.buffer.extend_from_slice(&chunk[..read]);

                    while let Some((packet, used)) = packet::parse(self.protocol, &session.buffer)? {
                        session.buffer.drain(..used);
                        self.received(packet, &mut waiting_pong)?;
                    }

                    if disconnect_deadline.is_some() && self.unacked.is_empty() {
                        return session.close().await;
                    }
                }
                request = self.requests.recv(), if can_send => match request {
                    Some(Request::Publish(message)) => self.publish(session, message).await?,
                    Some(Request::Disconnect) | None => {
                        if self.unacked.is_empty() {
                            return session.close().await;
                        }
                        disconnect_deadline = Some(Instant::now() + DISCONNECT_TIMEOUT);
                    }
                },
                _ = ping.tick() => {
                    if waiting_pong {
                        return Err(String::from("no answer to the keep alive ping"));
                    }
                    session.write(&packet::pingreq()).await?;
                    waiting_pong = true;
                }
                _ = sleep_until(disconnect_deadline.unwrap_or_else(Instant::now)), if disconnect_deadline.is_some() => {
                    warn!("{} MQTT messages not acknowledged before disconnecting", self.unacked.len());
                    return session.close().await;
                }
            }
        }
    }
}

impl Session {
    async fn write(&mut self, packet: &[u8]) -> Result<(), String> {
        let write = async {
            self.writer.write_all(packet).await?;
            self.writer.flush().await
        };

        match timeout(WRITE_TIMEOUT, write).await {
            Ok(result) => result.map_err(|error| error.to_string()),
            Err(_) => Err(format!(
                "the broker did not read the data sent for {WRITE_TIMEOUT:?}"
            )),
        }
    }

    /// Reads the next whole packet, used before the session starts.
    async fn read_packet(&mut self, protocol: Protocol) -> Result<Incoming, String> {
        let mut chunk = [0; 1024];
        loop {
            if let Some((packet, used)) = packet::parse(protocol, &self.buffer)? {
                self.buffer.drain(..used);
                return Ok(packet);
            }

            let read = self
                .reader
                .read(&mut chunk)
                .await
                .map_err(|error| error.to_string())?;
            if read == 0 {
                return Err(String::from(
                    "connection closed by the broker before accepting it",
                ));
            }
            self.buffer.extend_from_slice(&chunk[..read]);
        }
    }

    /// Normal disconnection: the broker discards the will.
    async fn close(&mut self) -> Result<(), String> {
        self.write(&packet::disconnect()).await?;
        // Closes TLS properly, the broker may already be gone.
        let _ = timeout(Duration::from_secs(1), self.writer.shutdown()).await;
        Ok(())
    }
}

/// Waits for the connection task to stop, aborting it after `limit`.
pub async fn stop(task: JoinHandle<()>, limit: Duration) {
    let abort = task.abort_handle();
    if timeout(limit, task).await.is_err() {
        warn!("The MQTT connection did not stop in time");
        abort.abort();
    }
}
