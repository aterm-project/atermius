//! Hosted, read-only MCP tools and scheduled node availability checks.
//! An agent key is never an account bearer token. Tools cannot reach Vault
//! contents, publish endpoints, run commands, move money or issue credentials.
use super::*;
use axum::response::Response;

async fn event(tx: &mut Tx<'_>, uid: &str, agent: &str, action: &str, result: &str) -> Result<()> {
    sqlx::query("INSERT INTO biz_agent_events(owner,agent,action,result,created) VALUES(?,?,?,?,unixepoch())")
  .bind(uid).bind(agent).bind(action).bind(result).execute(&mut **tx).await.map_err(db)?;
    sqlx::query("DELETE FROM biz_agent_events WHERE owner=?1 AND id<=(SELECT id FROM biz_agent_events WHERE owner=?1 ORDER BY id DESC LIMIT 1 OFFSET 200)")
  .bind(uid).execute(&mut **tx).await.map_err(db)?;
    Ok(())
}
pub(super) fn command(op: &str) -> bool {
    matches!(
        op,
        "token_issue"
            | "token_approve"
            | "token_remove"
            | "check_set"
            | "check_remove"
            | "check_now"
    )
}
pub(super) async fn change(
    tx: &mut Tx<'_>,
    uid: &str,
    op: &str,
    key: &str,
    fresh: &str,
    v: &Value,
) -> Result<Value> {
    if !matches!(op, "token_remove" | "check_remove") {
        access::get(tx, uid).await?.require(access::PRO)?
    }
    match op {
        "token_issue" => {
            let a = access::get(tx, uid).await?;
            let team = if v["team"] == true {
                a.require(access::BUSINESS)?;
                Some(a.payer)
            } else {
                None
            };
            let token = format!("atmcp_{}", auth::random_token());
            let days = actions::number(v, "days", 1, 90)?;
            sqlx::query("DELETE FROM biz_agent_tokens WHERE owner=? AND expires<=unixepoch()")
                .bind(uid)
                .execute(&mut **tx)
                .await
                .map_err(db)?;
            check(sqlx::query("INSERT INTO biz_agent_tokens(id,owner,label,digest,created,expires,team,approved)
       SELECT ?1,?2,?3,?4,unixepoch(),?5,?6,CASE WHEN ?6 IS NULL OR ?6=?2 THEN unixepoch() END WHERE (SELECT COUNT(*) FROM biz_agent_tokens WHERE owner=?2)<5")
       .bind(fresh).bind(uid).bind(actions::text(v,"label",64)?).bind(crate::sha256_hex(token.as_bytes())).bind(now()+days*86400).bind(team)
       .execute(&mut **tx).await.map_err(db)?)?;
            return Ok(json!({"code":token}));
        }
        "token_approve" => {
            access::get(tx, uid).await?.require(access::BUSINESS)?;
            check(sqlx::query("UPDATE biz_agent_tokens SET approved=unixepoch() WHERE id=? AND team=? AND approved IS NULL AND expires>unixepoch()")
              .bind(key).bind(uid).execute(&mut **tx).await.map_err(db)?)?;
        }
        "token_remove" => check(
            sqlx::query("DELETE FROM biz_agent_tokens WHERE (owner=?1 OR team=?1) AND id=?2")
                .bind(uid)
                .bind(key)
                .execute(&mut **tx)
                .await
                .map_err(db)?,
        )?,
        "check_set" => {
            access::node_check(tx, uid, key).await?;
            let m = actions::number(v, "minutes", 5, 1440)?;
            sqlx::query("INSERT INTO biz_checks(id,owner,device_id,minutes,next_at) VALUES(?,?,?,?,unixepoch())
       ON CONFLICT(owner,device_id) DO UPDATE SET minutes=excluded.minutes,next_at=unixepoch()")
      .bind(fresh).bind(uid).bind(key).bind(m).execute(&mut **tx).await.map_err(db)?;
        }
        "check_now" => check(
            sqlx::query("UPDATE biz_checks SET next_at=unixepoch() WHERE owner=? AND id=?")
                .bind(uid)
                .bind(key)
                .execute(&mut **tx)
                .await
                .map_err(db)?,
        )?,
        "check_remove" => check(
            sqlx::query("DELETE FROM biz_checks WHERE owner=? AND id=?")
                .bind(uid)
                .bind(key)
                .execute(&mut **tx)
                .await
                .map_err(db)?,
        )?,
        _ => return Err(invalid("未知操作")),
    }
    Ok(json!({"ok":true}))
}
pub(super) async fn tick(state: &AppState) -> Result<()> {
    let due: Vec<String> = sqlx::query_scalar(
        "SELECT id FROM biz_checks WHERE next_at<=unixepoch() ORDER BY next_at LIMIT 50",
    )
    .fetch_all(&state.db)
    .await
    .map_err(db)?;
    for id in due {
        let mut tx = state.db.begin_with("BEGIN IMMEDIATE").await.map_err(db)?;
        let Some((uid,device,last)):Option<(String,String,String)>=sqlx::query_as("UPDATE biz_checks SET next_at=unixepoch()+minutes*60 WHERE id=? AND next_at<=unixepoch()
       RETURNING owner,device_id,last_state").bind(&id).fetch_optional(&mut *tx).await.map_err(db)? else{continue};
        let eligible:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM biz_access a JOIN biz_node_usage n ON n.owner=a.user_id WHERE a.user_id=? AND a.tier>=2 AND n.device_id=? AND n.position<=n.slots)").bind(&uid).bind(&device).fetch_one(&mut *tx).await.map_err(db)?;
        let status = if !eligible {
            "paused"
        } else if state
            .remote_access
            .live_devices(&uid)
            .get(&device)
            .is_some_and(|x| x.online && x.accepting)
        {
            "online"
        } else {
            "offline"
        };
        sqlx::query("UPDATE biz_checks SET last_run=unixepoch(),last_state=?1,failures=CASE WHEN ?1='offline' THEN failures+1 ELSE 0 END WHERE id=?2")
     .bind(status).bind(&id).execute(&mut *tx).await.map_err(db)?;
        if status != last {
            event(&mut tx, &uid, &device, "node_check", status).await?;
        }
        tx.commit().await.map_err(db)?;
    }
    Ok(())
}
pub(super) fn start(state: AppState) {
    tokio::spawn(async move {
        loop {
            if tick(&state).await.is_err() {
                tracing::warn!("Node check deferred")
            }
            tokio::time::sleep(std::time::Duration::from_secs(30)).await;
        }
    });
}

pub(super) async fn mcp(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<Value>,
) -> Result<Response> {
    if !access::enabled(&state) {
        return Err(ApiError::not_found());
    }
    if headers
        .get(header::ORIGIN)
        .is_some_and(|v| v.to_str().ok() != state.config.public_origin.as_deref())
    {
        return Err(ApiError::forbidden("ORIGIN_INVALID", "Untrusted origin"));
    }
    let token = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .filter(|s| s.starts_with("atmcp_") && s.len() == 49)
        .ok_or_else(ApiError::unauthorized)?;
    let mut tx = state.db.begin_with("BEGIN IMMEDIATE").await.map_err(db)?;
    let (uid,agent,team):(String,String,Option<String>)=sqlx::query_as("UPDATE biz_agent_tokens SET last_used=unixepoch() WHERE digest=? AND expires>unixepoch() AND approved IS NOT NULL RETURNING owner,label,team")
   .bind(crate::sha256_hex(token.as_bytes())).fetch_optional(&mut *tx).await.map_err(db)?.ok_or_else(ApiError::unauthorized)?;
    let a = access::get(&mut tx, &uid).await?;
    a.require(access::PRO)?;
    if let Some(sponsor) = &team {
        if a.payer != *sponsor {
            return Err(ApiError::unauthorized());
        }
        a.require(access::BUSINESS)?;
    }
    let request_id = &req["id"];
    let fail = |code: i32, message: &str| {
        Json(json!({"jsonrpc":"2.0","id":request_id,"error":{"code":code,"message":message}}))
            .into_response()
    };
    if req["jsonrpc"] != "2.0" || !req["method"].is_string() {
        return Ok(fail(-32600, "Invalid Request"));
    }
    if req.get("id").is_none() {
        return Ok(StatusCode::ACCEPTED.into_response());
    }
    let result = match req["method"].as_str().unwrap_or_default() {
        "initialize" => {
            json!({"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"atermius-cloud","version":"1.0.0"}})
        }
        "ping" => json!({}),
        "tools/list" => json!({"tools":[
         {"name":"nodes_list","description":"List my active Headless devices and availability. No addresses or credentials.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},
         {"name":"node_checks","description":"Read the last status of my scheduled checks.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}}
        ]}),
        "tools/call" => {
            let tool = req["params"]["name"].as_str().unwrap_or_default();
            if req["params"]
                .get("arguments")
                .is_some_and(|x| !x.as_object().is_some_and(|o| o.is_empty()))
            {
                return Ok(fail(-32602, "No arguments expected"));
            }
            let mut items = Vec::new();
            match tool{
    "nodes_list"=>{
      let rows=sqlx::query("SELECT n.device_id,d.name,n.owner FROM biz_node_usage n JOIN devices d ON d.device_id=n.device_id
          JOIN biz_nodes b ON b.device_id=n.device_id WHERE n.position<=n.slots AND
          ((?1 IS NULL AND n.owner=?2) OR (b.shared_with=?1 AND n.payer=?1)) ORDER BY n.position")
       .bind(team.as_deref()).bind(&uid).fetch_all(&mut *tx).await.map_err(db)?;
      for r in rows{
        let key:&str=r.get(0);
        let live=state.remote_access.live_devices(r.get(2));
        items.push(json!({"name":r.get::<String,_>(1),"online":live.get(key).is_some_and(|x|x.online&&x.accepting)}));
      }
    }
    "node_checks"=>{
     for row in sqlx::query("SELECT d.name,c.last_state,c.failures,c.last_run FROM biz_checks c JOIN devices d ON c.device_id=d.device_id
         JOIN biz_nodes n ON n.device_id=c.device_id JOIN biz_access a ON a.user_id=n.owner
         WHERE (?1 IS NULL AND c.owner=?2) OR (n.shared_with=?1 AND a.payer=?1) LIMIT 200")
       .bind(team.as_deref()).bind(&uid).fetch_all(&mut *tx).await.map_err(db)?{items.push(views::json_row(&row)?);}
    }
    _=>return Ok(fail(-32602,"Unknown tool"))
   }
            event(&mut tx, &uid, &agent, tool, "success").await?;
            if let Some(sponsor) = team
                && sponsor != uid
            {
                event(
                    &mut tx,
                    &sponsor,
                    &format!("{} · {}", uid, agent),
                    tool,
                    "success",
                )
                .await?;
            }
            json!({"content":[{"type":"text","text":serde_json::to_string(&items).map_err(db)?}],"isError":false})
        }
        _ => return Ok(fail(-32601, "Method not found")),
    };
    tx.commit().await.map_err(db)?;
    Ok(Json(json!({"jsonrpc":"2.0","id":request_id,"result":result})).into_response())
}
