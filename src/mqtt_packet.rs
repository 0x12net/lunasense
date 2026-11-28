//! Encoding and decoding of the MQTT 3.1.1 and 5 packets used by the client.
//!
//! MQTT 3.1.1: https://docs.oasis-open.org/mqtt/mqtt/v3.1.1/mqtt-v3.1.1.html
//! MQTT 5:     https://docs.oasis-open.org/mqtt/mqtt/v5.0/mqtt-v5.0.html

/// Incoming packets bigger than this are a protocol error: the broker only
/// sends small acknowledgements to a client that does not subscribe.
pub const MAX_INCOMING_PACKET_SIZE: usize = 64 * 1024;

/// Largest value of the variable byte integer encoding.
const MAX_VARINT: usize = 268_435_455;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Protocol {
    V311,
    V5,
}

impl Protocol {
    fn level(self) -> u8 {
        match self {
            Protocol::V311 => 4,
            Protocol::V5 => 5,
        }
    }
}

impl std::fmt::Display for Protocol {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(match self {
            Protocol::V311 => "MQTT 3.1.1",
            Protocol::V5 => "MQTT 5",
        })
    }
}

pub struct Will<'a> {
    pub topic: &'a str,
    pub payload: &'a [u8],
    pub retain: bool,
    /// MQTT 5 only: seconds before the broker publishes the will.
    pub delay: u32,
}

pub struct Connect<'a> {
    pub protocol: Protocol,
    pub client_id: &'a str,
    pub keep_alive: u16,
    pub username: Option<&'a str>,
    pub password: Option<&'a str>,
    pub will: Option<Will<'a>>,
    /// Discard the session kept by the broker.
    pub clean_start: bool,
    /// MQTT 5 only: seconds the broker keeps the session after a disconnection.
    pub session_expiry: u32,
}

pub struct Publish<'a> {
    pub topic: &'a str,
    pub payload: &'a [u8],
    pub qos: u8,
    pub retain: bool,
    /// Ignored for QoS 0.
    pub packet_id: u16,
    /// MQTT 5 only: seconds after which the broker discards the message.
    pub message_expiry: Option<u32>,
}

/// MQTT 5 CONNACK properties used by the client.
#[derive(Debug, Default, PartialEq)]
pub struct ConnAckProperties {
    pub receive_maximum: Option<u16>,
    pub server_keep_alive: Option<u16>,
    pub maximum_qos: Option<u8>,
    pub retain_available: Option<bool>,
    pub maximum_packet_size: Option<u32>,
    pub reason_string: Option<String>,
}

#[derive(Debug, PartialEq)]
pub enum Incoming {
    ConnAck {
        /// The broker resumed the previous session.
        session_present: bool,
        /// Return code (3.1.1) or reason code (5), 0 is success.
        code: u8,
        properties: ConnAckProperties,
    },
    PubAck {
        packet_id: u16,
        reason: u8,
        reason_string: Option<String>,
    },
    PingResp,
    Disconnect {
        reason: u8,
        reason_string: Option<String>,
    },
    /// Any other packet type, not expected by this client.
    Other(u8),
}

// Encoding

fn put_u16(buf: &mut Vec<u8>, value: u16) {
    buf.extend_from_slice(&value.to_be_bytes());
}

fn put_u32(buf: &mut Vec<u8>, value: u32) {
    buf.extend_from_slice(&value.to_be_bytes());
}

fn put_varint(buf: &mut Vec<u8>, mut value: usize) {
    loop {
        let mut byte = (value % 128) as u8;
        value /= 128;
        if value > 0 {
            byte |= 0x80;
        }
        buf.push(byte);
        if value == 0 {
            break;
        }
    }
}

fn put_binary(buf: &mut Vec<u8>, data: &[u8]) -> Result<(), String> {
    let len =
        u16::try_from(data.len()).map_err(|_| String::from("field longer than 65535 bytes"))?;
    put_u16(buf, len);
    buf.extend_from_slice(data);
    Ok(())
}

fn put_string(buf: &mut Vec<u8>, value: &str) -> Result<(), String> {
    put_binary(buf, value.as_bytes())
}

/// Prepends the MQTT 5 property length.
fn put_properties(buf: &mut Vec<u8>, properties: &[u8]) {
    put_varint(buf, properties.len());
    buf.extend_from_slice(properties);
}

/// Fixed header and remaining length followed by `body`.
fn packet(header: u8, body: &[u8]) -> Result<Vec<u8>, String> {
    if body.len() > MAX_VARINT {
        return Err(String::from("packet too large"));
    }

    let mut packet = Vec::with_capacity(body.len() + 5);
    packet.push(header);
    put_varint(&mut packet, body.len());
    packet.extend_from_slice(body);
    Ok(packet)
}

const PROPERTY_MESSAGE_EXPIRY: u8 = 0x02;
const PROPERTY_SESSION_EXPIRY: u8 = 0x11;
const PROPERTY_WILL_DELAY: u8 = 0x18;

pub fn connect(connect: &Connect) -> Result<Vec<u8>, String> {
    let v5 = connect.protocol == Protocol::V5;
    let mut body = Vec::new();

    put_string(&mut body, "MQTT")?;
    body.push(connect.protocol.level());

    let mut flags = 0;
    if connect.clean_start {
        flags |= 0x02;
    }
    if let Some(will) = &connect.will {
        flags |= 0x04 | (1 << 3); // will with QoS 1
        if will.retain {
            flags |= 0x20;
        }
    }
    if connect.username.is_some() {
        flags |= 0x80;
    }
    if connect.password.is_some() {
        flags |= 0x40;
    }
    body.push(flags);
    put_u16(&mut body, connect.keep_alive);

    if v5 {
        let mut properties = Vec::new();
        if connect.session_expiry > 0 {
            properties.push(PROPERTY_SESSION_EXPIRY);
            put_u32(&mut properties, connect.session_expiry);
        }
        put_properties(&mut body, &properties);
    }

    put_string(&mut body, connect.client_id)?;

    if let Some(will) = &connect.will {
        if v5 {
            let mut properties = Vec::new();
            if will.delay > 0 {
                properties.push(PROPERTY_WILL_DELAY);
                put_u32(&mut properties, will.delay);
            }
            put_properties(&mut body, &properties);
        }
        put_string(&mut body, will.topic)?;
        put_binary(&mut body, will.payload)?;
    }

    if let Some(username) = connect.username {
        put_string(&mut body, username)?;
    }
    if let Some(password) = connect.password {
        put_string(&mut body, password)?;
    }

    packet(0x10, &body)
}

pub fn publish(protocol: Protocol, publish: &Publish) -> Result<Vec<u8>, String> {
    let mut body = Vec::with_capacity(publish.topic.len() + publish.payload.len() + 16);

    put_string(&mut body, publish.topic)?;
    if publish.qos > 0 {
        put_u16(&mut body, publish.packet_id);
    }

    if protocol == Protocol::V5 {
        let mut properties = Vec::new();
        if let Some(expiry) = publish.message_expiry {
            properties.push(PROPERTY_MESSAGE_EXPIRY);
            put_u32(&mut properties, expiry);
        }
        put_properties(&mut body, &properties);
    }

    body.extend_from_slice(publish.payload);

    let header = 0x30 | (publish.qos << 1) | u8::from(publish.retain);
    packet(header, &body)
}

pub fn pingreq() -> Vec<u8> {
    vec![0xC0, 0x00]
}

/// Normal disconnection: the broker discards the will in both versions.
pub fn disconnect() -> Vec<u8> {
    vec![0xE0, 0x00]
}

// Decoding

struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn new(data: &'a [u8]) -> Reader<'a> {
        Reader { data, pos: 0 }
    }

    fn remaining(&self) -> usize {
        self.data.len() - self.pos
    }

    fn take(&mut self, len: usize) -> Result<&'a [u8], String> {
        if self.remaining() < len {
            return Err(String::from("malformed packet: truncated field"));
        }
        let slice = &self.data[self.pos..self.pos + len];
        self.pos += len;
        Ok(slice)
    }

    fn u8(&mut self) -> Result<u8, String> {
        Ok(self.take(1)?[0])
    }

    fn u16(&mut self) -> Result<u16, String> {
        Ok(u16::from_be_bytes(self.take(2)?.try_into().unwrap()))
    }

    fn u32(&mut self) -> Result<u32, String> {
        Ok(u32::from_be_bytes(self.take(4)?.try_into().unwrap()))
    }

    fn varint(&mut self) -> Result<usize, String> {
        let mut value = 0;
        for i in 0..4 {
            let byte = self.u8()?;
            value += usize::from(byte & 0x7F) << (7 * i);
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err(String::from(
            "malformed packet: variable byte integer too long",
        ))
    }

    fn binary(&mut self) -> Result<&'a [u8], String> {
        let len = self.u16()?;
        self.take(len.into())
    }

    fn string(&mut self) -> Result<String, String> {
        String::from_utf8(self.binary()?.to_vec())
            .map_err(|_| String::from("malformed packet: invalid UTF-8 string"))
    }
}

/// MQTT 5 property value.
enum Property {
    Byte(u8),
    U16(u16),
    U32(u32),
    Varint,
    String(String),
    Binary,
    Pair,
}

/// Reads one MQTT 5 property, every property type must be known to skip it.
fn property(reader: &mut Reader) -> Result<(u8, Property), String> {
    let id = reader.u8()?;
    let value = match id {
        0x01 | 0x17 | 0x19 | 0x24 | 0x25 | 0x28 | 0x29 | 0x2A => Property::Byte(reader.u8()?),
        0x13 | 0x21 | 0x22 | 0x23 => Property::U16(reader.u16()?),
        0x02 | 0x11 | 0x18 | 0x27 => Property::U32(reader.u32()?),
        0x0B => {
            reader.varint()?;
            Property::Varint
        }
        0x03 | 0x08 | 0x12 | 0x15 | 0x1A | 0x1C | 0x1F => Property::String(reader.string()?),
        0x09 | 0x16 => {
            reader.binary()?;
            Property::Binary
        }
        0x26 => {
            reader.string()?;
            reader.string()?;
            Property::Pair
        }
        id => return Err(format!("malformed packet: unknown property 0x{id:02X}")),
    };
    Ok((id, value))
}

/// Reads the MQTT 5 properties, calling `found` for each of them.
fn properties(reader: &mut Reader, mut found: impl FnMut(u8, Property)) -> Result<(), String> {
    let len = reader.varint()?;
    let mut properties = Reader::new(reader.take(len)?);

    while properties.remaining() > 0 {
        let (id, value) = property(&mut properties)?;
        found(id, value);
    }
    Ok(())
}

const PROPERTY_SERVER_KEEP_ALIVE: u8 = 0x13;
const PROPERTY_REASON_STRING: u8 = 0x1F;
const PROPERTY_RECEIVE_MAXIMUM: u8 = 0x21;
const PROPERTY_MAXIMUM_QOS: u8 = 0x24;
const PROPERTY_RETAIN_AVAILABLE: u8 = 0x25;
const PROPERTY_MAXIMUM_PACKET_SIZE: u8 = 0x27;

fn reason_string(reader: &mut Reader) -> Result<Option<String>, String> {
    let mut reason = None;
    properties(reader, |id, value| {
        if let (PROPERTY_REASON_STRING, Property::String(value)) = (id, value) {
            reason = Some(value);
        }
    })?;
    Ok(reason)
}

fn connack(protocol: Protocol, body: &[u8]) -> Result<Incoming, String> {
    let mut reader = Reader::new(body);
    let session_present = reader.u8()? & 0x01 != 0;
    let code = reader.u8()?;
    let mut props = ConnAckProperties::default();

    // A 3.1.1 broker answers a MQTT 5 CONNECT with a 3.1.1 CONNACK,
    // which has no properties.
    if protocol == Protocol::V5 && reader.remaining() > 0 {
        properties(&mut reader, |id, value| match (id, value) {
            (PROPERTY_RECEIVE_MAXIMUM, Property::U16(value)) => props.receive_maximum = Some(value),
            (PROPERTY_SERVER_KEEP_ALIVE, Property::U16(value)) => {
                props.server_keep_alive = Some(value)
            }
            (PROPERTY_MAXIMUM_QOS, Property::Byte(value)) => props.maximum_qos = Some(value),
            (PROPERTY_RETAIN_AVAILABLE, Property::Byte(value)) => {
                props.retain_available = Some(value != 0)
            }
            (PROPERTY_MAXIMUM_PACKET_SIZE, Property::U32(value)) => {
                props.maximum_packet_size = Some(value)
            }
            (PROPERTY_REASON_STRING, Property::String(value)) => props.reason_string = Some(value),
            _ => {}
        })?;
    }

    Ok(Incoming::ConnAck {
        session_present,
        code,
        properties: props,
    })
}

fn puback(protocol: Protocol, body: &[u8]) -> Result<Incoming, String> {
    let mut reader = Reader::new(body);
    let packet_id = reader.u16()?;
    let mut reason = 0;
    let mut reason_string = None;

    if protocol == Protocol::V5 && reader.remaining() > 0 {
        reason = reader.u8()?;
        if reader.remaining() > 0 {
            reason_string = self::reason_string(&mut reader)?;
        }
    }

    Ok(Incoming::PubAck {
        packet_id,
        reason,
        reason_string,
    })
}

fn disconnect_packet(protocol: Protocol, body: &[u8]) -> Result<Incoming, String> {
    let mut reader = Reader::new(body);
    let mut reason = 0;
    let mut reason_string = None;

    if protocol == Protocol::V5 && reader.remaining() > 0 {
        reason = reader.u8()?;
        if reader.remaining() > 0 {
            reason_string = self::reason_string(&mut reader)?;
        }
    }

    Ok(Incoming::Disconnect {
        reason,
        reason_string,
    })
}

/// Decodes the first packet of `buf`. Returns None if `buf` does not hold a
/// whole packet yet, otherwise the packet and the number of bytes it used.
pub fn parse(protocol: Protocol, buf: &[u8]) -> Result<Option<(Incoming, usize)>, String> {
    let Some(&header) = buf.first() else {
        return Ok(None);
    };

    // Remaining length: up to 4 bytes, possibly not received yet.
    let mut len = 0;
    let mut header_len = 1;
    loop {
        let Some(&byte) = buf.get(header_len) else {
            return Ok(None);
        };
        len += usize::from(byte & 0x7F) << (7 * (header_len - 1));
        header_len += 1;
        if byte & 0x80 == 0 {
            break;
        }
        if header_len == 5 {
            return Err(String::from("malformed packet: remaining length too long"));
        }
    }

    if len > MAX_INCOMING_PACKET_SIZE {
        return Err(format!("incoming packet of {len} bytes is too large"));
    }
    if buf.len() < header_len + len {
        return Ok(None);
    }

    let body = &buf[header_len..header_len + len];
    let packet = match header >> 4 {
        2 => connack(protocol, body)?,
        4 => puback(protocol, body)?,
        13 => Incoming::PingResp,
        14 => disconnect_packet(protocol, body)?,
        other => Incoming::Other(other),
    };

    Ok(Some((packet, header_len + len)))
}

/// Meaning of a MQTT 3.1.1 CONNACK return code.
pub fn connack_v311_name(code: u8) -> &'static str {
    match code {
        0 => "Connection accepted",
        1 => "Unacceptable protocol version",
        2 => "Identifier rejected",
        3 => "Server unavailable",
        4 => "Bad user name or password",
        5 => "Not authorized",
        _ => "Unknown return code",
    }
}

/// Meaning of a MQTT 5 reason code.
pub fn reason_name(code: u8) -> &'static str {
    match code {
        0x00 => "Success",
        0x04 => "Disconnect with Will Message",
        0x10 => "No matching subscribers",
        0x80 => "Unspecified error",
        0x81 => "Malformed Packet",
        0x82 => "Protocol Error",
        0x83 => "Implementation specific error",
        0x84 => "Unsupported Protocol Version",
        0x85 => "Client Identifier not valid",
        0x86 => "Bad User Name or Password",
        0x87 => "Not authorized",
        0x88 => "Server unavailable",
        0x89 => "Server busy",
        0x8A => "Banned",
        0x8B => "Server shutting down",
        0x8C => "Bad authentication method",
        0x8D => "Keep Alive timeout",
        0x8E => "Session taken over",
        0x90 => "Topic Name invalid",
        0x93 => "Receive Maximum exceeded",
        0x94 => "Topic Alias invalid",
        0x95 => "Packet too large",
        0x96 => "Message rate too high",
        0x97 => "Quota exceeded",
        0x98 => "Administrative action",
        0x99 => "Payload format invalid",
        0x9A => "Retain not supported",
        0x9B => "QoS not supported",
        0x9C => "Use another server",
        0x9D => "Server moved",
        0x9F => "Connection rate exceeded",
        _ => "Unknown reason code",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn varint(value: usize) -> Vec<u8> {
        let mut buf = Vec::new();
        put_varint(&mut buf, value);
        buf
    }

    #[test]
    fn variable_byte_integer() {
        // Examples of the specification.
        assert_eq!(vec![0x00], varint(0));
        assert_eq!(vec![0x7F], varint(127));
        assert_eq!(vec![0x80, 0x01], varint(128));
        assert_eq!(vec![0xFF, 0x7F], varint(16_383));
        assert_eq!(vec![0x80, 0x80, 0x01], varint(16_384));
        assert_eq!(vec![0xFF, 0xFF, 0xFF, 0x7F], varint(MAX_VARINT));

        for value in [
            0, 127, 128, 16_383, 16_384, 2_097_151, 2_097_152, MAX_VARINT,
        ] {
            assert_eq!(value, Reader::new(&varint(value)).varint().unwrap());
        }
    }

    fn will() -> Will<'static> {
        Will {
            topic: "s",
            payload: b"OFF",
            retain: true,
            delay: 10,
        }
    }

    #[test]
    fn connect_v311() {
        let packet = connect(&Connect {
            protocol: Protocol::V311,
            client_id: "pc",
            keep_alive: 30,
            username: Some("u"),
            password: Some("p"),
            will: Some(will()),
            clean_start: true,
            session_expiry: 10,
        })
        .unwrap();

        #[rustfmt::skip]
        let expected = [
            0x10, 28,
            0, 4, b'M', b'Q', b'T', b'T', 4,
            0x80 | 0x40 | 0x20 | 0x08 | 0x04 | 0x02, // user, password, will retain, QoS 1, will, clean
            0, 30,
            0, 2, b'p', b'c',
            0, 1, b's',
            0, 3, b'O', b'F', b'F',
            0, 1, b'u',
            0, 1, b'p',
        ];
        assert_eq!(expected.as_slice(), packet.as_slice());
    }

    #[test]
    fn connect_v5() {
        let packet = connect(&Connect {
            protocol: Protocol::V5,
            client_id: "pc",
            keep_alive: 30,
            username: None,
            password: None,
            will: Some(will()),
            clean_start: false,
            session_expiry: 10,
        })
        .unwrap();

        #[rustfmt::skip]
        let expected = [
            0x10, 34,
            0, 4, b'M', b'Q', b'T', b'T', 5,
            0x20 | 0x08 | 0x04, // will retain, QoS 1, will, session resumed
            0, 30,
            5, 0x11, 0, 0, 0, 10,       // session expiry
            0, 2, b'p', b'c',
            5, 0x18, 0, 0, 0, 10,       // will delay
            0, 1, b's',
            0, 3, b'O', b'F', b'F',
        ];
        assert_eq!(expected.as_slice(), packet.as_slice());
    }

    #[test]
    fn publish_packets() {
        let message = Publish {
            topic: "a/b",
            payload: b"42",
            qos: 1,
            retain: true,
            packet_id: 7,
            message_expiry: Some(60),
        };

        assert_eq!(
            vec![0x33, 9, 0, 3, b'a', b'/', b'b', 0, 7, b'4', b'2'],
            publish(Protocol::V311, &message).unwrap()
        );
        assert_eq!(
            vec![
                0x33, 15, 0, 3, b'a', b'/', b'b', 0, 7, 5, 0x02, 0, 0, 0, 60, b'4', b'2'
            ],
            publish(Protocol::V5, &message).unwrap()
        );

        let qos0 = Publish {
            qos: 0,
            retain: false,
            message_expiry: None,
            ..message
        };
        assert_eq!(
            vec![0x30, 8, 0, 3, b'a', b'/', b'b', 0, b'4', b'2'],
            publish(Protocol::V5, &qos0).unwrap()
        );
    }

    #[test]
    fn long_payload_uses_multi_byte_length() {
        let payload = vec![b'x'; 300];
        let packet = publish(
            Protocol::V311,
            &Publish {
                topic: "t",
                payload: &payload,
                qos: 0,
                retain: false,
                packet_id: 0,
                message_expiry: None,
            },
        )
        .unwrap();

        assert_eq!(&[0x30, 0xAF, 0x02], &packet[..3]); // 303 bytes
        assert_eq!(306, packet.len());
    }

    #[test]
    fn too_long_fields_are_rejected() {
        let topic = "t".repeat(70_000);
        let message = Publish {
            topic: &topic,
            payload: b"",
            qos: 0,
            retain: false,
            packet_id: 0,
            message_expiry: None,
        };
        assert!(publish(Protocol::V5, &message).is_err());
    }

    #[test]
    fn parse_connack() {
        let ok = |protocol, bytes: &[u8]| parse(protocol, bytes).unwrap().unwrap();

        assert_eq!(
            (
                Incoming::ConnAck {
                    session_present: false,
                    code: 0,
                    properties: ConnAckProperties::default()
                },
                4
            ),
            ok(Protocol::V311, &[0x20, 2, 0, 0])
        );

        // 3.1.1 broker refusing a MQTT 5 connection.
        assert_eq!(
            (
                Incoming::ConnAck {
                    session_present: false,
                    code: 1,
                    properties: ConnAckProperties::default()
                },
                4
            ),
            ok(Protocol::V5, &[0x20, 2, 0, 1])
        );

        #[rustfmt::skip]
        let connack = [
            0x20, 26,
            1, 0x86,
            23,
            0x21, 0, 10,                    // receive maximum
            0x13, 0, 20,                    // server keep alive
            0x24, 0,                        // maximum QoS
            0x25, 0,                        // retain not available
            0x26, 0, 1, b'k', 0, 1, b'v',   // user property, skipped
            0x1F, 0, 3, b'b', b'a', b'd',   // reason string
        ];
        assert_eq!(
            (
                Incoming::ConnAck {
                    session_present: true,
                    code: 0x86,
                    properties: ConnAckProperties {
                        receive_maximum: Some(10),
                        server_keep_alive: Some(20),
                        maximum_qos: Some(0),
                        retain_available: Some(false),
                        maximum_packet_size: None,
                        reason_string: Some("bad".to_string()),
                    }
                },
                28
            ),
            ok(Protocol::V5, &connack)
        );
    }

    #[test]
    fn parse_puback_and_disconnect() {
        let ok = |protocol, bytes: &[u8]| parse(protocol, bytes).unwrap().unwrap().0;
        let puback = |packet_id, reason, reason_string: Option<&str>| Incoming::PubAck {
            packet_id,
            reason,
            reason_string: reason_string.map(str::to_string),
        };

        assert_eq!(puback(5, 0, None), ok(Protocol::V311, &[0x40, 2, 0, 5]));
        assert_eq!(puback(5, 0, None), ok(Protocol::V5, &[0x40, 2, 0, 5]));
        assert_eq!(
            puback(5, 0x87, None),
            ok(Protocol::V5, &[0x40, 3, 0, 5, 0x87])
        );
        assert_eq!(
            puback(5, 0x87, Some("no")),
            ok(
                Protocol::V5,
                &[0x40, 9, 0, 5, 0x87, 5, 0x1F, 0, 2, b'n', b'o']
            )
        );

        assert_eq!(Incoming::PingResp, ok(Protocol::V5, &[0xD0, 0]));
        assert_eq!(
            Incoming::Disconnect {
                reason: 0x8E,
                reason_string: None
            },
            ok(Protocol::V5, &[0xE0, 1, 0x8E])
        );
        assert_eq!(Incoming::Other(3), ok(Protocol::V5, &[0x30, 0]));
    }

    #[test]
    fn partial_and_invalid_packets() {
        let packet = [0x40, 2, 0, 5, 0xD0, 0];

        // Not received yet.
        for len in 0..4 {
            assert_eq!(None, parse(Protocol::V5, &packet[..len]).unwrap());
        }
        // Two packets in the buffer: the first one is returned.
        assert_eq!(4, parse(Protocol::V5, &packet).unwrap().unwrap().1);
        // Length of a multi byte remaining length not received yet.
        assert_eq!(None, parse(Protocol::V5, &[0x30, 0x80]).unwrap());

        assert!(parse(Protocol::V5, &[0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]).is_err());
        assert!(parse(Protocol::V5, &[0x30, 0xFF, 0xFF, 0x7F]).is_err()); // too large
        assert!(parse(Protocol::V5, &[0x40, 1, 0]).is_err()); // truncated
        assert!(parse(Protocol::V5, &[0x20, 4, 0, 0, 1, 0x7F]).is_err()); // unknown property
    }

    /// Small deterministic random generator (xorshift64*): reproducible
    /// failures, no dependency.
    struct Random(u64);

    impl Random {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 >> 12;
            self.0 ^= self.0 << 25;
            self.0 ^= self.0 >> 27;
            self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }

        fn below(&mut self, n: usize) -> usize {
            (self.next() % n as u64) as usize
        }

        fn byte(&mut self) -> u8 {
            self.next() as u8
        }

        fn bytes(&mut self, len: usize) -> Vec<u8> {
            (0..len).map(|_| self.byte()).collect()
        }
    }

    /// Valid packets the broker sends, used as seeds for the mutations.
    #[rustfmt::skip]
    fn seeds() -> Vec<Vec<u8>> {
        vec![
            vec![0x20, 2, 0, 0],
            vec![0x20, 3, 1, 0, 0],
            vec![
                0x20, 26, 1, 0x86, 23,
                0x21, 0, 10, 0x13, 0, 20, 0x24, 0, 0x25, 0,
                0x26, 0, 1, b'k', 0, 1, b'v',
                0x1F, 0, 3, b'b', b'a', b'd',
            ],
            vec![0x20, 10, 0, 0, 7, 0x27, 0, 0, 1, 0, 0x22, 0, 5],
            vec![0x40, 2, 0, 5],
            vec![0x40, 3, 0, 5, 0x87],
            vec![0x40, 9, 0, 5, 0x87, 5, 0x1F, 0, 2, b'n', b'o'],
            vec![0xD0, 0],
            vec![0xE0, 0],
            vec![0xE0, 1, 0x8E],
            vec![0xE0, 7, 0x8E, 5, 0x1F, 0, 2, b'n', b'o'],
            vec![0x30, 5, 0, 1, b't', b'4', b'2'],
        ]
    }

    /// Changes a few bytes of `packet`: the parser must survive anything.
    fn mutate(random: &mut Random, packet: &[u8]) -> Vec<u8> {
        let mut packet = packet.to_vec();
        for _ in 0..1 + random.below(4) {
            match random.below(6) {
                0 if !packet.is_empty() => {
                    let i = random.below(packet.len());
                    packet[i] = random.byte();
                }
                1 if !packet.is_empty() => {
                    let i = random.below(packet.len());
                    packet[i] ^= 1 << random.below(8);
                }
                2 => {
                    let i = random.below(packet.len() + 1);
                    packet.insert(i, random.byte());
                }
                3 if !packet.is_empty() => {
                    packet.remove(random.below(packet.len()));
                }
                4 => packet.truncate(random.below(packet.len() + 1)),
                _ => {
                    // Interesting values: lengths, property ids.
                    let i = random.below(packet.len() + 1);
                    let value = [0x00, 0x01, 0x7F, 0x80, 0xFF, 0x1F, 0x26, 0x0B][random.below(8)];
                    packet.insert(i, value);
                }
            }
        }
        packet
    }

    /// Parses `buf` like the session does: packet after packet.
    fn parse_all(protocol: Protocol, mut buf: &[u8]) {
        while let Ok(Some((_, used))) = parse(protocol, buf) {
            assert!(
                used > 0 && used <= buf.len(),
                "used {used} of {}",
                buf.len()
            );
            buf = &buf[used..];
        }
    }

    #[test]
    fn parser_survives_random_input() {
        let mut random = Random(0x9E37_79B9_7F4A_7C15);
        let seeds = seeds();

        for _ in 0..100_000 {
            let protocol = if random.below(2) == 0 {
                Protocol::V5
            } else {
                Protocol::V311
            };

            // Mutated valid packets, alone or in a stream.
            let seed = &seeds[random.below(seeds.len())];
            parse_all(protocol, &mutate(&mut random, seed));

            let mut stream = Vec::new();
            for _ in 0..1 + random.below(4) {
                let seed = &seeds[random.below(seeds.len())];
                stream.extend(mutate(&mut random, seed));
            }
            parse_all(protocol, &stream);

            // Random bytes, with a plausible header.
            let len = random.below(64);
            let mut packet = random.bytes(len + 2);
            packet[0] = [0x20, 0x40, 0xD0, 0xE0, random.byte()][random.below(5)];
            packet[1] = len as u8;
            parse_all(protocol, &packet);
        }
    }

    #[test]
    fn variable_byte_integer_round_trip() {
        let mut random = Random(42);
        for _ in 0..100_000 {
            let value = random.below(MAX_VARINT + 1);
            let encoded = varint(value);
            assert!(encoded.len() <= 4);
            assert_eq!(value, Reader::new(&encoded).varint().unwrap());
        }
    }
}
