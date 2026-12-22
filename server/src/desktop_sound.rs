//! Sound of a gateway desktop session shares one WebSocket with the picture.
//! About 1.4 Mbit/s of PCM would hold the picture and the input back on a slow
//! line, so the server measures how long a WebSocket ping takes to come back
//! (it queues behind everything sent before it) and drops sound while that is
//! late. Only `blob`s of audio streams are dropped: the streams stay open and
//! the picture is forwarded unchanged.
use std::time::{Duration, Instant};

/// A ping this much slower than the best one seen means data is queueing.
const LATE: Duration = Duration::from_millis(700);
const PROBE_EVERY: Duration = Duration::from_millis(500);
/// How long sound stays dropped, doubled up to the maximum while the line
/// cannot carry it.
const HOLD: Duration = Duration::from_secs(3);
const HOLD_MAX: Duration = Duration::from_secs(30);
const SOUND_RECENT: Duration = Duration::from_secs(2);

/// What is known about the first stream. guacd (seen with 1.6.0) sometimes
/// starts the sound while the client is still joining and then never announces
/// it, though every chunk arrives. It opens the sound before any other stream
/// of a session, so the first stream counts as sound when nothing announced it
/// and it goes on from one frame to the next, which a picture never does. The
/// client does the same (`gateway_sound.dart`).
#[derive(Default, PartialEq)]
enum FirstStream {
    #[default]
    Silent,
    Heard,
    GoesOn,
    Announced,
}
const FIRST_STREAM: &str = "1";

#[derive(Default)]
pub(crate) struct SoundShedder {
    /// The start of an instruction whose end has not arrived.
    partial: Vec<u8>,
    streams: Vec<String>,
    first: FirstStream,
    /// Set for good when guacd's output cannot be followed: forward as is,
    /// because sound must never end a session.
    passthrough: bool,
    sound_at: Option<Instant>,
    probe: Option<(u64, Instant)>,
    probed_at: Option<Instant>,
    sequence: u64,
    best: Option<Duration>,
    drop_until: Option<Instant>,
    hold: Duration,
}

impl SoundShedder {
    /// The payload of a ping to send now, ahead of the next data.
    pub(crate) fn ping_due(&mut self, now: Instant) -> Option<[u8; 8]> {
        let flowing = self.sound_at.is_some_and(|at| now - at < SOUND_RECENT);
        if !flowing
            || self.probe.is_some()
            || self.probed_at.is_some_and(|at| now - at < PROBE_EVERY)
        {
            return None;
        }
        self.sequence += 1;
        self.probe = Some((self.sequence, now));
        self.probed_at = Some(now);
        Some(self.sequence.to_be_bytes())
    }

    pub(crate) fn pong(&mut self, payload: &[u8], now: Instant) {
        let Some((sequence, sent)) = self.probe else {
            return;
        };
        if payload != sequence.to_be_bytes() {
            return;
        }
        self.probe = None;
        let took = now - sent;
        if took > self.allowed() {
            self.shed(now);
        }
        self.best = Some(self.best.map_or(took, |best| best.min(took)));
    }

    fn allowed(&self) -> Duration {
        self.best.unwrap_or_default() + LATE
    }

    fn shed(&mut self, now: Instant) {
        if self.shedding(now) {
            return;
        }
        // Late again soon after sound came back: wait longer this time.
        let again = self
            .drop_until
            .is_some_and(|until| now - until < Duration::from_secs(10));
        self.hold = if again {
            (self.hold * 2).min(HOLD_MAX)
        } else {
            HOLD
        };
        self.drop_until = Some(now + self.hold);
    }

    fn shedding(&self, now: Instant) -> bool {
        self.drop_until.is_some_and(|until| now < until)
    }

    /// What to forward of `bytes`: whole instructions, without sound while the
    /// line is behind.
    pub(crate) fn filter(&mut self, bytes: &[u8], now: Instant) -> Vec<u8> {
        if self.passthrough {
            return bytes.to_vec();
        }
        // Only once a ping has come back: where something in between swallows
        // them, nothing is known and sound is left alone.
        if self.best.is_some()
            && self
                .probe
                .is_some_and(|(_, sent)| now - sent > self.allowed())
        {
            self.shed(now);
        }
        self.partial.extend_from_slice(bytes);
        let mut out = Vec::with_capacity(self.partial.len());
        let mut consumed = 0;
        loop {
            match crate::desktop::parse(&self.partial[consumed..]) {
                Ok(None) => break,
                Ok(Some((values, count))) => {
                    let whole = consumed..consumed + count;
                    consumed += count;
                    if !self.drops(&values, now) {
                        out.extend_from_slice(&self.partial[whole]);
                    }
                }
                Err(()) => {
                    self.passthrough = true;
                    out.extend_from_slice(&self.partial[consumed..]);
                    consumed = self.partial.len();
                    break;
                }
            }
        }
        self.partial.drain(..consumed);
        out
    }

    fn drops(&mut self, values: &[String], now: Instant) -> bool {
        let opcode = values[0].as_str();
        if matches!(opcode, "sync" | "nop") && self.first == FirstStream::Heard {
            self.first = FirstStream::GoesOn;
        }
        let Some(stream) = values.get(1) else {
            return false;
        };
        let first = stream == FIRST_STREAM;
        match opcode {
            "audio" | "img" | "video" | "file" | "pipe" | "clipboard" | "argv" | "end" => {
                if first {
                    self.first = if opcode == "end" {
                        FirstStream::Silent
                    } else {
                        FirstStream::Announced
                    };
                }
                if opcode != "audio" {
                    // Closed, or the index names something else now.
                    self.streams.retain(|open| open != stream);
                } else if !self.streams.contains(stream) && self.streams.len() < 8 {
                    self.streams.push(stream.clone());
                }
            }
            "blob" => {
                if first && self.first == FirstStream::Silent {
                    self.first = FirstStream::Heard;
                } else if first && self.first == FirstStream::GoesOn {
                    self.first = FirstStream::Announced;
                    self.streams.push(stream.clone());
                }
                if self.streams.contains(stream) {
                    self.sound_at = Some(now);
                    return self.shedding(now);
                }
            }
            _ => {}
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::encode;

    fn sound() -> String {
        encode(&["audio", "1", "audio/L16;rate=44100,channels=2"])
    }

    #[test]
    fn a_punctual_line_keeps_every_byte() {
        let mut shedder = SoundShedder::default();
        let start = Instant::now();
        let data = sound() + &encode(&["blob", "1", "AAAA"]) + &encode(&["sync", "5"]);
        // Split anywhere: only whole instructions leave, and nothing is lost.
        for cut in 0..data.len() {
            let mut shedder = SoundShedder::default();
            let mut out = shedder.filter(&data.as_bytes()[..cut], start);
            out.extend(shedder.filter(&data.as_bytes()[cut..], start));
            assert_eq!(out, data.as_bytes());
        }
        assert!(shedder.ping_due(start).is_none(), "no sound yet");
        shedder.filter(data.as_bytes(), start);
        let ping = shedder.ping_due(start).expect("sound is flowing");
        assert!(shedder.ping_due(start).is_none(), "one at a time");
        shedder.pong(&ping, start + Duration::from_millis(40));
        let blob = encode(&["blob", "1", "BBBB"]);
        assert_eq!(
            shedder.filter(blob.as_bytes(), start + Duration::from_millis(50)),
            blob.as_bytes()
        );
    }

    #[test]
    fn sound_that_was_never_announced_counts_as_sound() {
        let start = Instant::now();
        let blob = encode(&["blob", "1", "AAAA"]);
        let next = encode(&["sync", "5"]) + &blob;
        for frame in [next.clone(), encode(&["nop"]) + &blob] {
            let mut shedder = SoundShedder::default();
            assert_eq!(shedder.filter(blob.as_bytes(), start), blob.as_bytes());
            assert!(shedder.ping_due(start).is_none(), "may be a picture");
            assert_eq!(shedder.filter(frame.as_bytes(), start), frame.as_bytes());
            let ping = shedder.ping_due(start).expect("sound is flowing");
            shedder.pong(&ping, start);
            shedder.shed(start);
            assert!(shedder.filter(blob.as_bytes(), start).is_empty());
        }
        // Pictures: ended before the next frame, or announced.
        let mut shedder = SoundShedder::default();
        shedder.filter(
            (blob.clone() + &encode(&["end", "1"]) + &next).as_bytes(),
            start,
        );
        assert!(shedder.ping_due(start).is_none());
        let mut shedder = SoundShedder::default();
        let img = encode(&["img", "1", "14", "0", "image/png", "0", "0"]);
        shedder.filter((img + &blob + &next).as_bytes(), start);
        assert!(shedder.ping_due(start).is_none());
    }

    #[test]
    fn a_late_line_drops_sound_only_and_recovers() {
        let mut shedder = SoundShedder::default();
        let start = Instant::now();
        let blob = encode(&["blob", "1", "AAAA"]);
        let picture = encode(&["img", "3", "14", "0", "image/png", "0", "0"])
            + &encode(&["blob", "3", "CCCC"])
            + &encode(&["end", "3"]);
        shedder.filter((sound() + &blob).as_bytes(), start);
        let ping = shedder.ping_due(start).unwrap();
        shedder.pong(&ping, start);
        let start = start + PROBE_EVERY;
        shedder.filter(blob.as_bytes(), start);
        let ping = shedder.ping_due(start).unwrap();
        // Unanswered for longer than allowed: shed without waiting for it.
        let late = start + Duration::from_millis(800);
        assert_eq!(
            shedder.filter((blob.clone() + &picture).as_bytes(), late),
            picture.as_bytes()
        );
        shedder.pong(&ping, late);
        let end = encode(&["end", "1"]);
        assert_eq!(shedder.filter(end.as_bytes(), late), end.as_bytes());
        shedder.filter(sound().as_bytes(), late);
        assert!(shedder.filter(blob.as_bytes(), late).is_empty());
        assert_eq!(
            shedder.filter(blob.as_bytes(), late + HOLD),
            blob.as_bytes()
        );
        // Late again right away: held longer.
        let again = late + HOLD + Duration::from_secs(1);
        let ping = shedder.ping_due(again).unwrap();
        shedder.pong(&ping, again + Duration::from_secs(2));
        let later = again + Duration::from_secs(2) + HOLD;
        assert!(shedder.filter(blob.as_bytes(), later).is_empty());
    }

    #[test]
    fn pings_that_never_return_drop_nothing() {
        let mut shedder = SoundShedder::default();
        let start = Instant::now();
        let blob = encode(&["blob", "1", "AAAA"]);
        shedder.filter((sound() + &blob).as_bytes(), start);
        assert!(shedder.ping_due(start).is_some());
        assert_eq!(
            shedder.filter(blob.as_bytes(), start + Duration::from_secs(60)),
            blob.as_bytes()
        );
    }

    #[test]
    fn unreadable_output_is_forwarded_as_is() {
        let mut shedder = SoundShedder::default();
        let start = Instant::now();
        assert_eq!(shedder.filter(b"nonsense;", start), b"nonsense;");
        assert_eq!(shedder.filter(b"3.ab", start), b"3.ab");
    }
}
