import { Entitlements, Packs } from "./nodes";
import type { Form } from "./ui";
import { afterDiscount } from "./amount.mjs";
import React, { useState } from "react";
import {
  Users,
  Coins,
  ArrowRight,
  Layers3,
  LifeBuoy,
  ScrollText,
  Wallet,
  Send,
  ClipboardCheck,
  ChartColumnIncreasing,
  ShieldCheck,
  Gift,
  ArrowUpRight,
  type LucideIcon,
} from "lucide-react";
import type { Row, Me } from "./api";
import { money, fmt, Empty } from "./ui";

type Stat = [string, React.ReactNode, LucideIcon, string];
export function Stats({ items }: { items: Stat[] }) {
  return (
    <div className="stats">
      {items.map(([title, value, Icon, caption]) => (
        <section key={title} className="card stat">
          <div className="stat-label">
            <span>{title}</span>
            <Icon size={18} />
          </div>
          <strong>{value}</strong>
          <small>{caption}</small>
        </section>
      ))}
    </div>
  );
}
export function Tabs({
  options,
  value,
  onChange,
}: {
  options: [string, string][];
  value: string;
  onChange: (x: string) => void;
}) {
  return (
    <div className="tabs">
      {options.map(([id, title]) => (
        <button
          key={id}
          aria-pressed={id === value}
          className={value === id ? "chosen" : ""}
          onClick={() => onChange(id)}
        >
          {title}
        </button>
      ))}
    </div>
  );
}
function Chart({ series }: { series: Row[] }) {
  const [metric, change] = useState("revenue");
  const top = Math.max(...series.map((x) => x[metric]), 1);
  const scale =
    metric === "revenue" ? Math.ceil(top / 400) * 400 : Math.ceil(top / 4) * 4;
  const y = (n: number) => 170 - (n / scale) * 155;
  const x = (n: number) => 8 + n * 42;
  const points = series.map((r, i) => x(i) + "," + y(r[metric])).join(" ");
  const display = (amount: number) =>
    metric === "revenue" ? money(amount) : amount;
  const [hover, pick] = useState<number | null>(null);
  return (
    <section className="card chart">
      <div className="panel-head">
        <h2>近 14 天趋势</h2>
        <Tabs
          value={metric}
          onChange={change}
          options={[
            ["revenue", "套餐收入"],
            ["users", "新用户"],
            ["signups", "推广注册"],
          ]}
        />
      </div>
      <div className="chart-caption">
        {series[hover ?? 13]?.day} ·{" "}
        {display(series[hover ?? 13]?.[metric] || 0)} <span>UTC</span>
      </div>
      <div className="graph">
        <div className="axis">
          {[4, 3, 2, 1, 0].map((i) => (
            <span key={i}>
              {metric === "revenue"
                ? "USD " + (scale * i) / 400
                : (scale * i) / 4}
            </span>
          ))}
        </div>
        <div className="plot">
          <svg
            viewBox="0 0 562 180"
            preserveAspectRatio="none"
            aria-label="近十四天数据趋势"
            onPointerLeave={() => pick(null)}
          >
            <defs>
              <linearGradient id="wash" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0" stopColor="var(--blue)" stopOpacity=".20" />
                <stop offset="1" stopColor="var(--blue)" stopOpacity="0" />
              </linearGradient>
            </defs>
            {[0, 1, 2, 3, 4].map((i) => (
              <line
                key={i}
                x1="0"
                x2="562"
                y1={y((i * scale) / 4)}
                y2={y((i * scale) / 4)}
                stroke="var(--line)"
                strokeDasharray="4 4"
              />
            ))}
            <polygon
              fill="url(#wash)"
              points={"8,170 " + points + " 554,170"}
            />
            <polyline
              fill="none"
              stroke="var(--blue)"
              strokeWidth="2.3"
              strokeLinejoin="round"
              points={points}
            />
            {series.map((r, i) => (
              <g key={r.day}>
                <circle
                  cx={x(i)}
                  cy={y(r[metric])}
                  r={hover === i ? 5 : 2.8}
                  fill="var(--card)"
                  strokeWidth="2"
                  stroke="var(--blue)"
                />
                <rect
                  x={x(i) - 20}
                  width="42"
                  height="180"
                  fill="transparent"
                  onPointerEnter={() => pick(i)}
                >
                  <title>{r.day + " · " + display(r[metric])}</title>
                </rect>
              </g>
            ))}
          </svg>
          <div className="axis-x">
            {series
              .filter((_, i) => [0, 3, 6, 9, 13].includes(i))
              .map((r) => (
                <span key={r.day}>{r.day.slice(5)}</span>
              ))}
          </div>
        </div>
      </div>
    </section>
  );
}
export function Dashboard({
  data: d,
  go,
}: {
  data: Row;
  go: (page: string) => void;
}) {
  return (
    <>
      <Stats
        items={[
          ["正常账户", d.users, Users, d.subscribers + " 位订阅用户"],
          [
            "套餐收入",
            money(d.revenue),
            ChartColumnIncreasing,
            "累计实收 · 已扣除退款订单",
          ],
          [
            "用户余额",
            money(d.balance),
            Wallet,
            "累计充值 " + money(d.recharge),
          ],
          ["推广注册", d.signups, Send, d.clicks + " 次链接访问"],
        ]}
      />
      <div className="grid2">
        <Chart series={d.series} />
        <section className="card tasks">
          <h2>待办事项</h2>
          {(
            [
              ["orders", "待核款订单", d.submitted, ScrollText],
              ["withdrawals", "提现申请", d.withdrawals, Coins],
              ["advertisers", "广告商申请", d.advertisers, ClipboardCheck],
              ["tickets", "待回复工单", d.tickets, LifeBuoy],
            ] as [string, string, number, LucideIcon][]
          ).map(([k, t, n, Icon]) => (
            <button key={k} onClick={() => go(k)}>
              <Icon size={17} />
              {t}
              <b>{n}</b>
              <ArrowRight size={15} />
            </button>
          ))}
        </section>
      </div>
      <section className="card">
        <h2>常用操作</h2>
        <div className="quick">
          {[
            ["plans", "管理套餐", d.plans + " 个在售"],
            ["online", "创建邀请", "用户与管理员邀请"],
            ["rewards", "审核佣金", money(d.frozen) + " 待审核"],
            ["reports", "财务报表", "查看每日收支"],
          ].map(([k, t, s]) => (
            <button key={k} onClick={() => go(k)}>
              <b>{t}</b>
              <span>{s}</span>
              <ArrowUpRight size={16} />
            </button>
          ))}
        </div>
      </section>
    </>
  );
}
export function Member({
  me,
  go,
  posts,
}: {
  me: Me;
  go: (p: string) => void;
  posts: Row[];
}) {
  const p = me.profile;
  return (
    <>
      <section className="hero">
        <div>
          <small>当前套餐</small>
          <h1>{p.subscription?.name || p.plan || "基础账户"}</h1>
          <p>
            保险库上限 {p.limit} 个 · Web 中继并发 {p.connections} 路　
            {(p.subscription?.until ?? p.ends)
              ? "订阅至 " + fmt(p.subscription?.until ?? p.ends)
              : "暂无付费订阅"}
            {p.subscription && (
              <>
                <br />
                Headless 节点 {p.subscription.used} / {p.subscription.nodes} 台
                {p.subscription.seat
                  ? " · 团队成员"
                  : p.subscription.team
                    ? " · 含 3 个席位"
                    : ""}
              </>
            )}
          </p>
        </div>
        <button className="primary" onClick={() => go("store")}>
          查看套餐 <ArrowRight size={16} />
        </button>
      </section>
      <Stats
        items={[
          ["账户余额", money(p.balance), Wallet, p.unpaid + " 笔待处理订单"],
          ["可用收益", money(p.earnings), Gift, money(p.frozen) + " 待审核"],
          ["邀请注册", p.invited, Users, "含邀请码和推广链接"],
          ["进行中工单", p.tickets, LifeBuoy, "客服与支持"],
        ]}
      />
      {p.notice && (
        <section className="card">
          <h2>服务公告</h2>
          <p className="pre">{p.notice}</p>
        </section>
      )}
      <section className="card">
        <h2>快捷入口</h2>
        <div className="quick">
          {[
            ["invite", "邀请好友", "创建邀请码"],
            ["wallet", "我的钱包", "充值与兑换"],
            ["advertiser", "广告合作", "申请与管理推广"],
            ["tickets", "客服工单", "提交问题"],
          ].map(([k, t, s]) => (
            <button key={k} onClick={() => go(k)}>
              <b>{t}</b>
              <span>{s}</span>
              <ArrowUpRight size={16} />
            </button>
          ))}
        </div>
      </section>
      {posts.length > 0 && <Posts rows={posts} />}
    </>
  );
}
export function Posts({ rows }: { rows: Row[] }) {
  return (
    <div className="tiles">
      {rows.length ? (
        rows.map((r) => (
          <article key={r.id} className="card article">
            <small>
              {
                (
                  {
                    help: "帮助",
                    ad: "广告",
                    material: "推广素材",
                    notice: "公告",
                  } as Row
                )[r.kind]
              }
              　·　{fmt(r.created)}
            </small>
            <h2>{r.title}</h2>
            <p className="pre">{r.body}</p>
            {r.url && (
              <a
                href={r.url}
                rel="noreferrer noopener"
                target="_blank"
                className="link"
              >
                打开链接 <ArrowUpRight size={15} />
              </a>
            )}
          </article>
        ))
      ) : (
        <Empty />
      )}
    </div>
  );
}
export function Pricing({
  me,
  rows: allRows,
  open,
  buy,
}: {
  me: Me;
  rows: Row[];
  open: (form: Form) => void;
  buy: (r: Row) => void;
}) {
  const profile = me.profile;
  const rows = allRows.filter((r) => !r.extra_nodes);
  const ent = profile.subscription;
  const [period, setPeriod] = useState("30");
  const categories: [string, string][] = [
    ["30", "月付 · 30 天"],
    ["365", "年付 · 365 天"],
    ["other", "其他期限"],
  ];
  const key = (row: Row) =>
    [30, 365].includes(row.days) ? String(row.days) : "other";
  const options = categories.filter(([term]) =>
    rows.some((row) => key(row) === term),
  );
  const current = options.some(([t]) => t === period)
    ? period
    : options[0]?.[0];
  const visible = rows.filter((row) => key(row) === current);
  const paidPrice = (r: Row) => afterDiscount(r.price, profile.discount);
  const baseline = ent
    ? 0
    : profile.settings.base_connections || profile.connection_cap;
  return (
    <>
      <section className="card store-summary">
        <div>
          <h2>
            {ent ? "Free" : "基础版"} · {money(0)}
          </h2>
          <p className="muted">
            {ent
              ? "个人加密同步 · 本地 SSH、CLI 和独立 MCP 免费"
              : profile.base + " 个保险库 · " + baseline + " 路 Web 中继"}
          </p>
        </div>
        {options.length > 1 && (
          <Tabs value={current!} onChange={setPeriod} options={options} />
        )}
      </section>
      <div className="tiles plans">
        {visible.length ? (
          visible.map((r) => {
            const monthly =
              r.family &&
              rows.find(
                (other) => other.family === r.family && other.days === 30,
              );
            const saving =
              r.days === 365 && monthly
                ? paidPrice(monthly) * 12 - paidPrice(r)
                : 0;
            const slots = Math.min(
              profile.connection_cap,
              Math.max(baseline, r.connections),
            );
            const name = r.family
              ? r.name.replace(/ · (30|365) 天$/, "")
              : r.name;
            const renewed = ent
              ? !ent.seat && ent.tier === r.tier
              : profile.plan === r.name;
            return (
              <section
                className={
                  "card price-card " + (r.family === "team" ? "highlight" : "")
                }
                key={r.id}
              >
                <div className="panel-head">
                  <h2>{name}</h2>
                  {renewed ? (
                    <span className="badge enabled">当前套餐</span>
                  ) : (
                    <Layers3 size={21} />
                  )}
                </div>
                <div className="amount">
                  {money(paidPrice(r))}
                  <small> / {r.days} 天</small>
                </div>
                <div className="price-note">
                  {saving > 0
                    ? "比购买 12 个月付周期节省 " + money(saving)
                    : profile.discount
                      ? "已计入用户分组优惠"
                      : "按账户计费"}
                </div>
                <p className="pre">{r.description}</p>
                {ent && <Entitlements tier={r.tier} />}
                <p>
                  <ShieldCheck size={16} /> 可加入{" "}
                  {Math.max(profile.base, r.vaults)} 个保险库
                </p>
                <p>
                  <ShieldCheck size={16} /> {slots} 路 Web 中继并发
                </p>
                <p>
                  <ShieldCheck size={16} /> 同档续费自动顺延
                </p>
                <button className="primary large" onClick={() => buy(r)}>
                  {renewed ? "续费" : "选购 " + name} <ArrowRight size={16} />
                </button>
              </section>
            );
          })
        ) : (
          <section className="card">
            <Empty text="暂无在售套餐" />
          </section>
        )}
      </div>
      <Packs
        rows={allRows.filter((r) => r.extra_nodes > 0)}
        me={me}
        open={open}
      />
      <section className="card store-notes">
        <h2>购买说明</h2>
        <p>
          所有金额均为 USD。
          {ent
            ? "Business 含持有人及另外 2 名成员，共享 20 台节点。云资源需单独申请，由运营方确认费用和可用性。"
            : "套餐按单个账户生效。"}
          不同档位的有效期各自计算，重叠期间按最高权益生效。
        </p>
        <p>
          到期后恢复基础额度，已有保险库不会被删除。Web
          中继额度适用于经服务器中继的新连接，不限制客户端本地直连。
        </p>
        {!profile.settings.channel && !profile.settings.stripe && (
          <p>
            当前支持使用账户余额支付。可在{" "}
            <a className="link" href="/user/wallet">
              我的钱包
            </a>{" "}
            兑换礼品卡，或通过{" "}
            <a className="link" href="/user/tickets">
              客服工单
            </a>{" "}
            申请人工开通。
          </p>
        )}
      </section>
    </>
  );
}
