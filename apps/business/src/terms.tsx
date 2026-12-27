import { type Row, act } from "./api";
import { type Form, field, money } from "./ui";
import { fixed } from "./amount.mjs";

export const landings: [string, string][] = [
  ["/", "工作区登录"],
  ["/user", "用户中心"],
  ["/user/store", "套餐商店"],
  ["/user/content", "公告与帮助"],
];

function decodeTiers(raw: string) {
  const lines = raw
    .trim()
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  if (lines.length > 5) throw Error("最多支持 5 档注册奖励");
  let previous = 1;
  return lines.map((s) => {
    const parts = s.split(/[,，\s]+/);
    const n = Number(parts[0]);
    if (parts.length !== 2 || !Number.isInteger(n) || n <= previous)
      throw Error("每行填写起始人数和单价，人数从 2 开始递增");
    previous = n;
    return [n, fixed(parts[1])];
  });
}
export function adForm(r: Row, s: Row): Form {
  const v = r.terms
    ? JSON.parse(r.terms)
    : {
        signup: s.signup,
        first: s.ad_bps,
        repeat: s.ad_bps,
        hold_days: s.hold_days,
        monthly: 0,
        daily: 0,
        term_days: 0,
        tiers: [],
      };
  return {
    title: "合作计划 · " + r.name,
    message:
      "单价或比例为 0 表示不发放对应奖励。日限额、月预算和返佣期限为 0 表示不限。所有广告链接共用预算，待审核奖励占用额度，驳回后释放。",
    fields: [
      field("signup", "每次有效注册奖励（USD）", "money", v.signup / 100),
      field("monthly", "每月注册预算（USD）", "money", v.monthly / 100),
      field("daily", "每日计费人数上限", "int", v.daily),
      {
        ...field(
          "tiers",
          "阶梯奖励（USD，选填）",
          "memo",
          v.tiers.map(([n, a]: number[]) => n + " " + a / 100).join("\n"),
          true,
        ),
        hint: "每行填写起始人数和单价。例如 10 5.50 表示本月第 10 人起，每人 USD 5.50。最多 5 档。",
      },
      field("first", "首购比例（%）", "percent", v.first / 100),
      field("repeat", "复购比例（%）", "percent", v.repeat / 100),
      field("term_days", "订单返佣期限（自注册起算，天）", "int", v.term_days),
      field("hold_days", "观察期（天）", "int", v.hold_days),
    ],
    run: (values, request) =>
      act(
        "terms",
        { id: r.id, terms: { ...values, tiers: decodeTiers(values.tiers) } },
        request,
      ),
  };
}
export function Terms({ profile: p }: { profile: Row }) {
  const t = p.ad_terms,
    s = p.settings;
  if (!t)
    return (
      <p>
        每个有效注册 {money(s.signup)} · 订单返佣 {s.ad_bps / 100}% · 观察期{" "}
        {s.hold_days} 天
      </p>
    );
  const [count, used, today] = p.ad_usage;
  return (
    <>
      <p>
        注册单价 {money(t.signup)} · 首购 {t.first / 100}% · 复购{" "}
        {t.repeat / 100}% · 观察期 {t.hold_days} 天
      </p>
      <p>
        本月计费 {count} 人，已占用 {money(used)} /{" "}
        {t.monthly ? money(t.monthly) : "不限额"}　今日计费 {today} /{" "}
        {t.daily || "不限"} 人
      </p>
      {t.term_days > 0 && (
        <p>自用户注册起 {t.term_days} 天内的订单计入返佣。</p>
      )}
      {t.tiers.length > 0 && (
        <p>
          {t.tiers
            .map(([n, a]: number[]) => "第 " + n + " 人起 " + money(a) + "/人")
            .join(" · ")}
        </p>
      )}
    </>
  );
}
