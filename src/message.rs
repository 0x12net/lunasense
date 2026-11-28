#[derive(Debug, Clone)]
pub struct Message {
    pub topic: String,
    pub value: String,
    pub retain: bool,
    /// MQTT 5 only: seconds after which the broker discards the message.
    pub expiry: Option<u32>,
}
