//! Optional USD storefront. The free tier is the instance floor, never an
//! order. Only seed a new, empty catalog and never undo administrator edits.
use super::*;

pub(super) async fn initialize(tx: &mut Tx<'_>) -> Result<()> {
    let first = sqlx::query(
        "UPDATE biz_settings SET catalog='usd-v1',base_connections=8
        WHERE id=1 AND catalog='' AND NOT EXISTS(SELECT 1 FROM biz_plans)",
    )
    .execute(&mut **tx)
    .await
    .map_err(db)?;
    if first.rows_affected() == 0 {
        return Ok(());
    }
    for (family, label, monthly, vaults, connections, description) in [
        (
            "pro",
            "Pro",
            300,
            25,
            16,
            "适合个人开发者，按项目整理主机与凭据。",
        ),
        (
            "team",
            "Team",
            900,
            75,
            32,
            "适合跨项目协作，在多个团队保险库之间切换。",
        ),
        (
            "business",
            "Business",
            2900,
            200,
            64,
            "适合多客户运维，同时管理更多独立环境。",
        ),
    ] {
        for (days, price) in [(30, monthly), (365, monthly * 10)] {
            sqlx::query("INSERT INTO biz_plans(id,name,description,price,days,vaults,active,created,family,connections)
              VALUES(?,?,?,?,?,?,1,unixepoch(),?,?)")
                .bind(format!("usd-{family}-{days}")).bind(format!("{label} · {days} 天"))
                .bind(description).bind(price).bind(days).bind(vaults).bind(family).bind(connections)
                .execute(&mut **tx).await.map_err(db)?;
        }
    }
    Ok(())
}

pub(super) async fn connection_limit(tx: &mut Tx<'_>, user: &str, ceiling: usize) -> Result<usize> {
    let (floor,paid):(i64,Option<i64>)=sqlx::query_as("SELECT base_connections,
        (SELECT MAX(connections) FROM biz_orders WHERE user_id=? AND state='paid' AND starts<=unixepoch() AND ends>unixepoch())
        FROM biz_settings WHERE id=1")
        .bind(user).fetch_one(&mut **tx).await.map_err(db)?;
    if floor == 0 {
        return Ok(ceiling);
    }
    Ok(ceiling.min(floor.max(paid.unwrap_or_default()) as usize))
}
