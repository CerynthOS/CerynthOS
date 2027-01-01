use cerynth_ipc::{Frame, RequestEnvelope, ResponseEnvelope};

/// Parse one request frame.
///
/// # Errors
///
/// Returns an error if the bytes are not a valid request envelope.
pub fn decode_request(bytes: &[u8]) -> Result<RequestEnvelope, serde_json::Error> {
    RequestEnvelope::from_line(bytes)
}

/// Serialize one response frame.
///
/// # Errors
///
/// Returns an error if the response cannot be serialized.
pub fn encode_response(response: &ResponseEnvelope) -> Result<Vec<u8>, serde_json::Error> {
    response.to_line()
}
