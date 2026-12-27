use std::{
    io,
    sync::{Arc, Mutex},
};

#[derive(Clone)]
struct SharedLog(Arc<Mutex<Vec<u8>>>);

impl io::Write for SharedLog {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for SharedLog {
    type Writer = Self;

    fn make_writer(&'a self) -> Self::Writer {
        self.clone()
    }
}

#[test]
fn trace_logging_never_dumps_websocket_or_http_frames() {
    for spec in [
        "trace",
        "tungstenite=trace,tokio_tungstenite=trace,hyper=trace,trace",
    ] {
        let captured = Arc::new(Mutex::new(Vec::new()));
        let subscriber = tracing_subscriber::fmt()
            .without_time()
            .with_ansi(false)
            .with_env_filter(super::log_env_filter(tracing_subscriber::EnvFilter::new(
                spec,
            )))
            .with_writer(SharedLog(captured.clone()))
            .finish();
        tracing::subscriber::with_default(subscriber, || {
            tracing::trace!(target: "tungstenite::protocol", "Received message TUNGSTENITE_TICKET");
            tracing::debug!(target: "tokio_tungstenite::compat", "TOKIO_TUNGSTENITE_FRAME");
            tracing::trace!(target: "hyper::proto::h1", "HYPER_HEADERS");
            tracing::trace!(target: "h2::codec", "H2_FRAME");
            tracing::warn!(target: "tungstenite::protocol", "TUNGSTENITE_WARNING");
            tracing::trace!(target: "atermius_server::remote_link", "OWN_TRACE");
        });
        let logs = String::from_utf8(captured.lock().unwrap().clone()).unwrap();
        for secret in [
            "TUNGSTENITE_TICKET",
            "TOKIO_TUNGSTENITE_FRAME",
            "HYPER_HEADERS",
            "H2_FRAME",
        ] {
            assert!(!logs.contains(secret), "{spec}: logs leaked {secret}");
        }
        assert!(
            logs.contains("TUNGSTENITE_WARNING"),
            "{spec}: warnings stay"
        );
        assert!(logs.contains("OWN_TRACE"), "{spec}: own trace stays");
    }
}
