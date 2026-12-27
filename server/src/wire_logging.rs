/// Crates whose DEBUG/TRACE output dumps whole WebSocket messages or HTTP
/// frames. Those carry one-use tickets (remote access, notifications,
/// gateway) and handshake bodies, so they stay at INFO whatever RUST_LOG
/// asks for: turning trace logging on never writes them to the log.
pub const WIRE_LOG_CAPS: &[&str] = &[
    "tungstenite=info",
    "tokio_tungstenite=info",
    "hyper=info",
    "hyper_util=info",
    "h2=info",
];

/// The server's log filter: [base] (normally RUST_LOG) with
/// [WIRE_LOG_CAPS] applied on top.
pub fn log_env_filter(base: tracing_subscriber::EnvFilter) -> tracing_subscriber::EnvFilter {
    WIRE_LOG_CAPS.iter().fold(base, |filter, cap| {
        filter.add_directive(cap.parse().expect("static log directive"))
    })
}

#[cfg(test)]
mod tests;
