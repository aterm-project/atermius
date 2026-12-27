//! Commission policy is recorded on the sale, while first/repeat and budget
//! checks run in the serialized settlement or registration transaction.
use super::*;
use serde::Serialize;
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Terms {
    pub signup: i64,
    pub monthly: i64,
    pub daily: i64,
    pub tiers: Vec<(i64, i64)>,
    pub first: i64,
    pub repeat: i64,
    pub term_days: i64,
    pub hold_days: i64,
}
impl Terms {
    pub(super) fn validate(&self) -> Result<()> {
        if !(0..=1_000_000).contains(&self.signup)
            || !(0..=100_000_000).contains(&self.monthly)
            || !(0..=100000).contains(&self.daily)
            || !(0..=10000).contains(&self.first)
            || !(0..=10000).contains(&self.repeat)
            || !(0..=3650).contains(&self.term_days)
            || !(0..=365).contains(&self.hold_days)
            || self.tiers.len() > 5
        {
            return Err(invalid("合作计划数值超出范围"));
        }
        let mut prev = 1;
        for &(threshold, amount) in &self.tiers {
            if threshold <= prev
                || threshold > 1_000_000
                || !(1..=1_000_000).contains(&amount)
                || self.signup == 0
            {
                return Err(invalid("阶梯人数须从 2 起递增，并启用注册奖励"));
            }
            prev = threshold;
        }
        Ok(())
    }
    fn price(&self, month_count: i64, spent: i64, today: i64) -> Option<i64> {
        let unit = self
            .tiers
            .iter()
            .rev()
            .find(|(from, _)| month_count + 1 >= *from)
            .map(|t| t.1)
            .unwrap_or(self.signup);
        if unit <= 0
            || self.daily > 0 && today >= self.daily
            || self.monthly > 0 && spent + unit > self.monthly
        {
            None
        } else {
            Some(unit)
        }
    }
}
pub(super) async fn terms(tx: &mut Tx<'_>, owner: &str) -> Result<Terms> {
    let row=sqlx::query("SELECT s.signup,s.ad_bps,s.hold_days,a.terms FROM biz_settings s LEFT JOIN biz_advertisers a ON a.user_id=?")
  .bind(owner).fetch_one(&mut **tx).await.map_err(db)?;
    if let Some(terms) = row.get::<Option<String>, _>("terms") {
        return serde_json::from_str(&terms).map_err(db);
    }
    Ok(Terms {
        signup: row.get("signup"),
        monthly: 0,
        daily: 0,
        tiers: Vec::new(),
        first: row.get("ad_bps"),
        repeat: row.get("ad_bps"),
        hold_days: row.get("hold_days"),
        term_days: 0,
    })
}
pub(super) async fn usage(tx: &mut Tx<'_>, owner: &str) -> Result<(i64, i64, i64)> {
    sqlx::query_as("SELECT COUNT(*),COALESCE(SUM(amount),0),COUNT(*) FILTER(WHERE created>=unixepoch('now','start of day')) FROM biz_rewards
 WHERE user_id=? AND kind='signup' AND state IN ('pending','released') AND created>=unixepoch('now','start of month')")
 .bind(owner).fetch_one(&mut **tx).await.map_err(db)
}
pub(super) async fn signup(tx: &mut Tx<'_>, owner: &str, user: &str) -> Result<()> {
    let plan = terms(tx, owner).await?;
    let (month, spent, today) = usage(tx, owner).await?;
    if let Some(unit) = plan.price(month, spent, today) {
        sqlx::query("INSERT INTO biz_rewards(id,user_id,source,kind,ref,amount,release_at,state,created) VALUES(?,?,'ad','signup',?,?,?,'pending',?)")
  .bind(id()).bind(owner).bind(user).bind(unit).bind(now()+plan.hold_days*86400).bind(now()).execute(&mut **tx).await.map_err(db)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tiers_respect_day_and_shared_monthly_budget() {
        let mut t = Terms {
            signup: 100,
            monthly: 410,
            daily: 2,
            tiers: vec![(2, 150), (5, 200)],
            first: 800,
            repeat: 500,
            term_days: 60,
            hold_days: 7,
        };
        t.validate().unwrap();
        assert_eq!(t.price(0, 0, 0), Some(100));
        assert_eq!(t.price(1, 100, 1), Some(150));
        assert_eq!(t.price(2, 250, 2), None);
        assert_eq!(t.price(3, 400, 0), None);
        t.tiers.push((3, 200));
        assert!(t.validate().is_err());
    }
}
