use super::*;

#[test]
fn history_page_limits_are_explicitly_bounded() {
    assert_eq!(parse_history_limit(None).unwrap(), 500);
    assert_eq!(parse_history_limit(Some("1")).unwrap(), 1);
    assert_eq!(parse_history_limit(Some("500")).unwrap(), 500);
    for invalid in [Some("0"), Some("501"), Some("-1"), Some("many")] {
        let error = parse_history_limit(invalid).unwrap_err();
        assert_eq!(error.status, StatusCode::BAD_REQUEST);
        assert_eq!(error.body.code, "INVALID_LIMIT");
    }
}

#[test]
fn history_snapshot_id_must_be_a_canonical_uuid() {
    let valid = Uuid::new_v4().to_string();
    assert_eq!(required_history_snapshot_id(Some(&valid)).unwrap(), valid);
    for invalid in [
        None,
        Some(""),
        Some("not-a-uuid"),
        Some("00000000-0000-0000-0000-00000000000A"),
    ] {
        let error = required_history_snapshot_id(invalid).unwrap_err();
        assert_eq!(error.status, StatusCode::BAD_REQUEST);
        assert_eq!(error.body.code, "INVALID_SNAPSHOT_ID");
    }
}

#[tokio::test]
async fn history_cursor_binds_route_snapshot_generation_and_paired_watermarks() {
    let (state, data_dir) = test_state("history-cursor").await;
    let bounds = HistoryBounds {
        revisions: 9_007_199_254_741_001,
        conflicts: 9_007_199_254_741_002,
    };
    let cursor = history_cursor(
        &state.instance.generation,
        &state.cursor_key,
        HistoryKind::Revisions,
        "vault-id",
        "snapshot-id",
        bounds,
        9_007_199_254_740_999,
    )
    .unwrap();
    assert_eq!(
        parse_history_cursor(
            &state.cursor_key,
            &state.instance.generation,
            HistoryKind::Revisions,
            "vault-id",
            "snapshot-id",
            bounds,
            &cursor,
        )
        .unwrap(),
        9_007_199_254_740_999
    );
    for (kind, vault, snapshot, cursor_bounds) in [
        (HistoryKind::Conflicts, "vault-id", "snapshot-id", bounds),
        (
            HistoryKind::Revisions,
            "another-vault",
            "snapshot-id",
            bounds,
        ),
        (
            HistoryKind::Revisions,
            "vault-id",
            "another-snapshot",
            bounds,
        ),
        (
            HistoryKind::Revisions,
            "vault-id",
            "snapshot-id",
            HistoryBounds {
                revisions: bounds.revisions + 1,
                conflicts: bounds.conflicts,
            },
        ),
    ] {
        let error = parse_history_cursor(
            &state.cursor_key,
            &state.instance.generation,
            kind,
            vault,
            snapshot,
            cursor_bounds,
            &cursor,
        )
        .unwrap_err();
        assert_eq!(error.status, StatusCode::BAD_REQUEST);
        assert_eq!(error.body.code, "INVALID_CURSOR");
    }

    let mut prior_generation = state.clone();
    let mut instance = (*state.instance).clone();
    instance.generation = Uuid::new_v4().to_string();
    prior_generation.instance = Arc::new(instance);
    let error = parse_history_cursor(
        &state.cursor_key,
        &prior_generation.instance.generation,
        HistoryKind::Revisions,
        "vault-id",
        "snapshot-id",
        bounds,
        &cursor,
    )
    .unwrap_err();
    assert_eq!(error.status, StatusCode::GONE);
    assert_eq!(error.body.code, "HISTORY_CURSOR_EXPIRED");

    drop(prior_generation);
    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[test]
fn foreign_generation_history_cursor_claim_is_scoped_recovery_hint_only() {
    let vault = Uuid::new_v4().to_string();
    let snapshot = Uuid::new_v4().to_string();
    let current_generation = Uuid::new_v4().to_string();
    let cursor_generation = Uuid::new_v4().to_string();
    let data = crate::jcs(&json!({
        "v": 1,
        "kind": "revisions",
        "vault_id": vault,
        "snapshot_id": snapshot,
        "generation": cursor_generation,
        // These values are shape-checked but remain untrusted and are
        // never used as authorization or query bounds.
        "high_watermark": "1",
        "conflict_high_watermark": "2",
        "after": "3",
    }))
    .unwrap();
    let encoded = URL_SAFE_NO_PAD.encode([data, vec![0x5a; 32]].concat());

    assert!(foreign_generation_history_cursor_claim(
        &encoded,
        HistoryKind::Revisions,
        &vault,
        &snapshot,
        &current_generation,
    ));
    assert!(!foreign_generation_history_cursor_claim(
        &encoded,
        HistoryKind::Conflicts,
        &vault,
        &snapshot,
        &current_generation,
    ));
    assert!(!foreign_generation_history_cursor_claim(
        &encoded,
        HistoryKind::Revisions,
        &Uuid::new_v4().to_string(),
        &snapshot,
        &current_generation,
    ));
    assert!(!foreign_generation_history_cursor_claim(
        &encoded,
        HistoryKind::Revisions,
        &vault,
        &Uuid::new_v4().to_string(),
        &current_generation,
    ));

    let same_generation_data = crate::jcs(&json!({
        "v": 1,
        "kind": "revisions",
        "vault_id": vault,
        "snapshot_id": snapshot,
        "generation": current_generation,
        "high_watermark": "1",
        "conflict_high_watermark": "1",
        "after": "0",
    }))
    .unwrap();
    let same_generation = URL_SAFE_NO_PAD.encode([same_generation_data, vec![0x5a; 32]].concat());
    assert!(!foreign_generation_history_cursor_claim(
        &same_generation,
        HistoryKind::Revisions,
        &vault,
        &snapshot,
        &current_generation,
    ));
    assert!(!foreign_generation_history_cursor_claim(
        &"A".repeat(MAX_SYNC_CURSOR_BYTES + 1),
        HistoryKind::Revisions,
        &vault,
        &snapshot,
        &current_generation,
    ));

    let noncanonical_sequence_data = crate::jcs(&json!({
        "v": 1,
        "kind": "revisions",
        "vault_id": vault,
        "snapshot_id": snapshot,
        "generation": cursor_generation,
        "high_watermark": "01",
        "conflict_high_watermark": "2",
        "after": "3",
    }))
    .unwrap();
    let noncanonical_sequence =
        URL_SAFE_NO_PAD.encode([noncanonical_sequence_data, vec![0x5a; 32]].concat());
    assert!(!foreign_generation_history_cursor_claim(
        &noncanonical_sequence,
        HistoryKind::Revisions,
        &vault,
        &snapshot,
        &current_generation,
    ));
}
