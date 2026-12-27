import { Managed, managed, levels } from "./nodes";
import { afterDiscount } from "./amount.mjs";
import { adForm, Terms, landings as appLandings } from "./terms";
import { useState, useEffect, type ReactNode } from "react";
import { Send, Gift, Layers, Plus, Wallet, Users, Clock } from "lucide-react";
import { api, act, view, ApiError, type Me, type Row } from "./api";
import { Stats, Tabs, Dashboard, Member, Pricing, Posts } from "./overview";
import {
  field,
  select,
  bool,
  btn,
  Table,
  Pager,
  Badge,
  CopyButton,
  Finder,
  money,
  fmt,
  label,
  short,
  when,
  price,
  kind,
  status,
  statusOn,
  idCol,
  identityCol,
  type Col,
  type Field,
  type Form,
} from "./ui";

const empty: Row[] = [];
const note = (n = "备注", required = true) =>
  field("note", n, "text", undefined, !required);
const copyUrl = (code: string) => (
  <span className="row-id">
    <code>{short(code)}</code>
    <CopyButton value={location.origin + "/r/" + code} />
  </span>
);
const toMoney = (v: number | undefined) =>
  v === undefined ? "" : (v / 100).toFixed(2);
const userLink = () => "/admin/users?workspace=1";
function Settings({
  s,
  edit,
  mode,
}: {
  s: Row;
  edit: () => void;
  mode: string;
}) {
  const channels = mode === "payments";
  const rows = channels
    ? [
        ["结算币种", "USD"],
        ["余额支付", "已启用"],
        ["Stripe Checkout", s.stripe ? "已配置" : "未配置服务端密钥"],
        ["人工收款", s.channel || "未启用"],
        ["核款说明", s.instructions || "—"],
      ]
    : [
        ["AFF 订单返佣", s.aff_bps / 100 + "%"],
        ["广告订单返佣", s.ad_bps / 100 + "%"],
        ["广告注册奖励", money(s.signup)],
        ["佣金观察期", s.hold_days + " 天"],
        ["最低提现", money(s.minimum)],
        ["允许提现申请", s.withdrawal_enabled ? "是" : "否"],
        ["允许余额转账", s.transfer_enabled ? "是" : "否"],
      ];
  return (
    <section className="card narrow">
      <div className="panel-head">
        <h2>{channels ? "收款配置" : "推广与结算规则"}</h2>
        <button className="secondary" onClick={edit}>
          编辑设置
        </button>
      </div>
      {rows.map(([k, v]) => (
        <div className="fact" key={k}>
          <span>{k}</span>
          <b className="pre">{v}</b>
        </div>
      ))}
      <p className="muted">
        {channels
          ? "人工核款请核对实际到账的金额和流水号。Stripe 仅在服务端配置密钥后可用。"
          : "比例按下单时的规则锁定。注册奖励限广告商渠道，充值和人工开通不产生返佣。"}
      </p>
    </section>
  );
}
function settingsFields(s: Row, mode: string) {
  return mode === "payments"
    ? [
        field("channel", "人工收款渠道名称", "text", s.channel, true),
        field(
          "instructions",
          "收款说明（与名称一起清空可停用）",
          "memo",
          s.instructions,
          true,
        ),
      ]
    : [
        field("aff_bps", "AFF 返佣比例（%）", "percent", toMoney(s.aff_bps)),
        field("ad_bps", "广告返佣比例（%）", "percent", toMoney(s.ad_bps)),
        field("signup", "广告注册奖励（USD）", "money", toMoney(s.signup)),
        field("hold_days", "观察天数", "int", s.hold_days),
        field("minimum", "最低提现金额（USD）", "money", toMoney(s.minimum)),
        bool("transfer_enabled", "允许余额转账", s.transfer_enabled),
        bool("withdrawal_enabled", "允许发起提现", s.withdrawal_enabled),
      ];
}
function Thread({ ticket, admin }: { ticket: Row; admin: boolean }) {
  const [data, set] = useState<Row>({}),
    [page, jump] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    view(
      "thread",
      admin,
      { thread: ticket.id, offset: String(page) },
      controller.signal,
    )
      .then(set)
      .catch((e) => {
        if (!controller.signal.aborted) set({ error: e.message });
      });
    return () => controller.abort();
  }, [ticket.id, admin, page]);
  return (
    <div className="thread">
      {data.error && <div role="alert">{data.error}</div>}
      {data.items?.map((m: Row) => (
        <div key={m.id} className={m.staff ? "staff" : ""}>
          <small>
            {m.staff ? "客服" : ticket.username} · {fmt(m.created)}
          </small>
          <p className="pre">{m.body}</p>
        </div>
      ))}
      <Pager offset={page} more={data.more} change={jump} />
    </div>
  );
}
interface Props {
  page: string;
  admin: boolean;
  me: Me;
  go: (p: string) => void;
  reload: number;
  open: (f: Form) => void;
  notice: (msg: string) => void;
  refresh: () => void;
  expired: () => void;
}
export function Page({
  page,
  admin,
  me,
  go,
  reload,
  open,
  notice,
  refresh,
  expired,
}: Props) {
  const profile = me.profile,
    s = profile.settings,
    root = me.role === "root",
    write = root || me.role === "admin";
  const [offset, jump] = useState(0),
    [q, search] = useState(""),
    [filter, choose] = useState("");
  const [result, set] = useState<Row | null>(null),
    [failure, fail] = useState(""),
    [loading, wait] = useState(false);
  const [landings, setLandings] = useState(appLandings);
  useEffect(() => {
    if (!["aff", "links", "advertiser"].includes(page)) return;
    const controller = new AbortController();
    fetch("/cloud/destinations.json", { signal: controller.signal, cache: "no-cache" })
      .then((res) => res.json())
      .then((rows) => {
        if (!Array.isArray(rows)) return;
        const choices = rows.filter((row): row is [string, string] =>
          Array.isArray(row) && typeof row[0] === "string" &&
          /^\/cloud\/(?:[a-z0-9-]+\/)*$/.test(row[0]) && typeof row[1] === "string"
        );
        if (!controller.signal.aborted) setLandings([...appLandings, ...choices]);
      })
      .catch(() => {}); // Older installations only have workspace destinations.
    return () => controller.abort();
  }, [page]);
  const tabs: Record<string, [string, string][]> = {
    orders: [
      ["", "全部订单"],
      ["plan", "套餐"],
      ["recharge", "充值"],
      ["grant", "人工开通"],
    ],
    finance: [
      ["", "全部流水"],
      ["recharge", "充值"],
      ["transfer_out", "转账"],
      ["withdraw", "提现"],
      ["refund", "余额退款"],
      ["commission", "佣金"],
    ],
    online: [
      ["", "用户邀请码"],
      ["operator", "管理员定向邀请"],
    ],
    links: [
      ["", "全部渠道"],
      ["source", "站点推广"],
      ["ad", "广告链接"],
      ["people", "注册归因"],
    ],
    rewards: [
      ["", "全部"],
      ["signup", "注册奖励"],
      ["order", "订单返佣"],
      ["aff", "AFF"],
      ["ad", "广告商"],
    ],
    content: [
      ["", "全部"],
      ["notice", "公告"],
      ["help", "帮助"],
      ["ad", "广告"],
      ...(admin ? [["material", "素材"] as [string, string]] : []),
    ],
    wallet: [
      ["", "全部流水"],
      ["balance", "账户余额"],
      ["earnings", "推广收益"],
    ],
  };
  const isInvite = page === "invite" || page === "online";
  const operator = page === "online" && filter === "operator";
  const sources: Record<string, string> = {
    store: "plans",
    finance: "ledger",
    wallet: "ledger",
    coupons: "codes",
    gifts: "codes",
    aff: "links",
    links: filter === "people" ? "referrals" : "links",
    advertiser: "links",
    content: "posts",
    materials: "posts",
  };
  const types: Record<string, string> = {
    coupons: "coupon",
    gifts: "gift",
    aff: "aff",
    advertiser: "ad",
    materials: "material",
  };
  const source = sources[page] || page || (admin ? "overview" : "posts");
  const kindParam = types[page] || filter;
  const local = page === "settings" || page === "payments";
  useEffect(() => {
    const ac = new AbortController(),
      sig = ac.signal;
    const params = { offset: String(offset), search: q, kind: kindParam };
    fail("");
    wait(true);
    set(null);
    async function load() {
      if (local) return {};
      if (isInvite) {
        if (operator)
          return api(
            "admin/account-invitations?with_email=true&with_issuer=true&limit=20&offset=" +
              offset,
            "GET",
            undefined,
            sig,
          );
        return api(
          (admin ? "admin/" : "") +
            "online?offset=" +
            offset +
            (q ? "&search=" + encodeURIComponent(q) : ""),
          "GET",
          undefined,
          sig,
        );
      }
      return view(source, admin, params, sig);
    }
    load()
      .then((v) => {
        if (!sig.aborted) set(v);
      })
      .catch((e) => {
        if (sig.aborted) return;
        if (e instanceof ApiError && e.status === 401) expired();
        else fail(e.message);
      })
      .finally(() => {
        if (!sig.aborted) wait(false);
      });
    return () => ac.abort();
  }, [admin, offset, q, source, kindParam, isInvite, operator, local, reload]);
  const data = result || {},
    rows: Row[] = data.items ?? data.invitations ?? empty;
  function doAct(
    title: string,
    action: string,
    props: Row = {},
    fields: Field[] = [],
    message?: string,
    danger = false,
    extra?: ReactNode,
  ) {
    open({
      title,
      fields,
      message,
      danger,
      extra,
      run: (values, request) =>
        act(
          action,
          {
            ...props,
            ...values,
            ...(values.tier ? { tier: Number(values.tier) } : {}),
          },
          request,
        ),
    });
  }
  function invite() {
    open(
      operator
        ? {
            title: "定向邀请",
            message: "受邀者须使用指定的用户名或邮箱注册。",
            fields: [
              field("username", "用户名或邮箱"),
              field("days", "有效天数（1–30）", "int", 7),
            ],
            run: async (v) => {
              const r = await api("admin/account-invitations", "POST", {
                username: v.username,
                expires_in_seconds: v.days * 86400,
              });
              return { code: r.invitation.token };
            },
          }
        : {
            title: "创建一次性邀请码",
            message: "请将生成的码私下发给受邀人。邀请码不授予保险库权限。",
            run: async () => ({
              code: (await api("online/invitations", "POST", {})).token,
            }),
          },
    );
  }
  function revoke(r: Row) {
    open({
      title: "撤销邀请",
      danger: true,
      message: "此操作会立即使该邀请码失效。",
      run: () =>
        api(
          operator
            ? "admin/account-invitations/" + r.invitation_id + "/revoke"
            : (admin ? "admin/" : "") +
                "online/invitations/" +
                r.id +
                "/revoke",
          "POST",
          {},
        ),
    });
  }
  function invitationRules() {
    const c = data.settings;
    open({
      title: "邀请规则与服务公告",
      message:
        "每日按 UTC 重置。个人额度为 0 会关闭用户邀请并撤销所有未使用的用户邀请码。",
      fields: [
        field("member_daily", "个人每日限额（0–100）", "int", c.member_daily),
        field(
          "instance_daily",
          "全站每日限额（1–10000）",
          "int",
          c.instance_daily,
        ),
        field("lifetime_days", "有效期（1–30 天）", "int", c.lifetime_days),
        field("notice", "服务公告", "memo", c.notice, true),
      ],
      run: (v) =>
        api("admin/online/settings", "PUT", { ...v, revision: c.revision }),
    });
  }
  function planForm(r?: Row, pack = false) {
    if (pack || r?.extra_nodes) {
      doAct(
        r ? "编辑节点包" : "新建节点包",
        "plan_save",
        { id: r?.id, tier: 0, extra_nodes: r?.extra_nodes },
        [
          field("name", "商品名称", "text", r?.name),
          field("price", "售价（USD）", "money", toMoney(r?.price)),
          field("days", "有效天数", "int", r?.days ?? 30),
          ...(!r
            ? [field("extra_nodes", "增加节点数（1–200）", "int", 1)]
            : []),
          field("description", "说明", "memo", r?.description, true),
          bool("active", "立即上架", r ? r.active === 1 : false),
        ],
        "仅付费主账户可加购。已售商品的节点数量与有效期不会改变。",
      );
      return;
    }
    doAct(
      r ? "编辑套餐" : "新建套餐",
      "plan_save",
      { id: r?.id, tier: r?.tier },
      [
        ...(!r && profile.subscription
          ? [
              select("tier", "权益档位", [
                ["1", "Basic · 1 台"],
                ["2", "Pro · 5 台"],
                ["3", "Business · 20 台，3 人"],
              ]),
            ]
          : []),
        field("name", "套餐名称", "text", r?.name),
        field("description", "权益说明", "memo", r?.description, true),
        field("price", "售价（USD）", "money", toMoney(r?.price)),
        field("days", "有效天数", "int", r?.days ?? 30),
        field(
          "vaults",
          "保险库上限（至少 " + profile.base + " 个）",
          "int",
          r?.vaults ?? Math.max(10, profile.base),
        ),
        field(
          "connections",
          "Web 中继并发上限（最高 " + profile.connection_cap + "）",
          "int",
          r?.connections || s.base_connections || profile.connection_cap,
        ),
        bool("active", "立即上架", r ? r.active === 1 : false),
      ],
      "修改只影响之后创建的订单。",
    );
  }
  function publish(r?: Row) {
    doAct(r ? "更新内容" : "发布内容", "publish", { id: r?.id }, [
      select(
        "kind",
        "类型",
        [
          ["notice", "公告"],
          ["help", "帮助"],
          ["ad", "用户中心广告"],
          ["material", "推广素材"],
        ],
        r?.kind || filter || "notice",
      ),
      field("title", "标题", "text", r?.title),
      field("body", "正文", "memo", r?.body),
      field("url", "HTTPS 链接", "url", r?.url, true),
      bool("active", "立即发布", r ? r.active === 1 : true),
    ]);
  }
  const groupForm = (r?: Row) =>
    doAct(r ? "编辑分组" : "新建分组", "group", { id: r?.id }, [
      field("name", "分组名称", "text", r?.name),
      field(
        "discount",
        "减免百分比（0–99）",
        "percent",
        toMoney(r?.discount ?? 0),
      ),
    ]);
  async function userForm(r: Row, grant: boolean) {
    try {
      const items: Row[] = [];
      for (let start = 0; start <= 10000; start += 50) {
        const response = await view(grant ? "plans" : "groups", true, {
          offset: String(start),
        });
        items.push(...response.items);
        if (!response.more) break;
      }
      if (grant) {
        const active = items.filter((item) => item.active);
        if (!active.length) {
          notice("请先创建并上架套餐");
          return;
        }
        doAct(
          "人工开通 · " + r.username,
          "grant",
          { user: r.id },
          [
            select(
              "plan",
              "套餐",
              active.map((p) => [p.id, p.name + " · " + money(p.price)]),
            ),
            note("开通依据"),
          ],
          "此操作直接授予套餐权益，金额为 0，不产生佣金。",
        );
      } else
        doAct(
          "编辑用户 · " + r.username,
          "profile",
          { id: r.id },
          [
            {
              ...select(
                "group_id",
                "分组",
                [
                  ["", "不分组"],
                  ...items.map((p) => [p.id, p.name] as [string, string]),
                ],
                r.group_id || "",
              ),
              optional: true,
            },
            note("内部备注", false),
          ].map((f) => (f.name === "note" ? { ...f, initial: r.memo } : f)),
        );
    } catch (e) {
      notice((e as Error).message);
    }
  }
  function linkForm() {
    const k = page === "aff" ? "aff" : page === "advertiser" ? "ad" : "source";
    doAct(
      "创建推广链接",
      admin ? "source" : "new_link",
      { kind: k },
      [
        ...(admin && k === "aff"
          ? [field("user", "邀请人账户 ID（从用户管理复制）")]
          : []),
        field("title", "推广名称"),
        field("channel", "渠道，如官网、社群或博客"),
        select("landing", "落地页", landings, landings.find(([url]) => url === "/cloud/zh/")?.[0] || "/"),
      ],
      "链接用于来源归因。受邀人仍须持有有效注册邀请码。",
    );
  }
  function orderActions(r: Row) {
    const processing = r.state === "pending" || r.state === "submitted";
    const manual = r.channel !== "stripe";
    const prefix = r.title + " · " + money(r.amount) + " · " + short(r.id);
    const ref = [field("ref", "核对后的实收流水号", "text", r.ref || "")];
    const inspect = () =>
      open({
        title: r.title,
        extra: (
          <>
            {[
              ["订单号", r.id],
              ["用户", r.username],
              ["金额", money(r.amount)],
              ...(r.extra_nodes
                ? [["增加节点", String(r.extra_nodes)]]
                : r.kind === "recharge"
                  ? []
                  : [
                      ["保险库上限", String(r.vaults)],
                      [
                        "Web 中继并发",
                        String(
                          r.connections ||
                            s.base_connections ||
                            profile.connection_cap,
                        ),
                      ],
                    ]),
              ["支付渠道", label(r.channel)],
              ["凭证 / 流水号", r.ref],
              ["起始时间", fmt(r.starts)],
              ["到期时间", fmt(r.ends)],
              ["退款时间", fmt(r.refunded)],
              ["备注", r.note],
            ].map(([k, v]) => (
              <div key={k} className="fact">
                <span>{k}</span>
                <b>{v || "—"}</b>
              </div>
            ))}
          </>
        ),
      });
    return (
      <>
        {btn("详情", inspect)}
        {admin &&
          processing &&
          manual &&
          btn("确认收款", () =>
            doAct(
              "确认收款",
              "confirm",
              { id: r.id },
              ref,
              "请先核实真实到账。" + prefix + " · " + r.username,
              true,
            ),
          )}
        {!admin &&
          r.state === "pending" &&
          manual &&
          r.kind === "plan" &&
          btn("余额支付", () =>
            doAct(
              "余额支付",
              "wallet",
              { id: r.id },
              [],
              prefix + "　可用余额 " + money(profile.balance),
            ),
          )}
        {!admin &&
          r.state === "pending" &&
          manual &&
          s.channel &&
          btn("提交凭证", () =>
            doAct(
              "人工支付 · " + s.channel,
              "submit",
              { id: r.id },
              [field("ref", "付款流水号")],
              prefix + "\n" + s.instructions,
            ),
          )}
        {!admin &&
          r.state === "pending" &&
          s.stripe &&
          btn("Stripe 支付", () =>
            open({
              title: "跳转至 Stripe 收银台",
              message: prefix + "。跳转后这笔订单将锁定为 Stripe 支付。",
              run: async () => {
                const res = await api("business/checkout/" + r.id, "POST", {});
                location.assign(res.url);
              },
            }),
          )}
        {!manual &&
          r.ref &&
          ["pending", "paid"].includes(r.state) &&
          btn("同步支付", () =>
            open({
              title: "核对 Stripe 状态",
              message: "按渠道实际支付状态更新订单。仅支持全额退款。",
              run: () => api("business/sync/" + r.id, "POST", {}),
            }),
          )}
        {processing &&
          (manual || !r.ref) &&
          btn(
            "取消",
            () =>
              doAct(
                "取消订单",
                admin ? "admin_cancel" : "cancel",
                { id: r.id },
                [],
                prefix,
                true,
              ),
            true,
          )}
        {admin &&
          r.state === "paid" &&
          manual &&
          btn(
            r.amount ? "退款" : "撤销权益",
            () =>
              doAct(
                "确认退回",
                "refund",
                { id: r.id },
                [note("退款原因或回执号")],
                prefix +
                  "。余额支付自动退回。线下收款需先实际退款，此处登记结果。",
                true,
              ),
            true,
          )}
      </>
    );
  }
  function ticket(r: Row) {
    const fields = [field("body", "回复内容", "memo")],
      extra = <Thread ticket={r} admin={admin} />;
    if (r.state === "closed" || (admin && !write))
      open({ title: r.title, extra });
    else
      doAct(
        r.title,
        admin ? "staff_reply" : "reply",
        { id: r.id },
        fields,
        undefined,
        false,
        extra,
      );
  }
  let columns: Col[] = [],
    actions: ((r: Row) => ReactNode) | undefined;
  const tools: ReactNode[] = [];
  function add(title: string, fn: () => unknown, primary = true) {
    tools.push(
      <button
        key={title}
        className={primary ? "primary" : "secondary"}
        onClick={fn}
      >
        {primary && <Plus size={15} />}
        {title}
      </button>,
    );
  }
  let above: ReactNode = null;
  const ownStatus: Col = ["status", "状态", (r) => <Badge state={r.status} />];
  const ad = profile.advertiser;
  switch (page) {
    case "users":
      if (write) add("定向邀请", () => go("online?tab=operator"));
      tools.push(
        <a key="old" className="secondary" href={userLink()}>
          账户与设备权限
        </a>,
      );
      columns = [
        [
          "username",
          "用户名",
          (r) => (
            <div>
              <b>{r.username}</b>
              <small>{r.email !== r.username && r.email}</small>
            </div>
          ),
        ],
        idCol,
        status,
        ["team", "分组"],
        ...(profile.subscription
          ? [["tier", "权益档位", (r: Row) => levels[r.tier] || "—"] as Col]
          : []),
        ["plan", "当前套餐"],
        when("ends", "订阅到期"),
        price("balance", "余额"),
        ["sessions", "会话"],
        ["devices", "设备"],
        when("registered", "注册时间"),
        ["memo", "备注"],
      ];
      if (write)
        actions = (r) => (
          <>
            {r.state === "active" && btn("分组", () => userForm(r, false))}
            {root &&
              r.state === "active" &&
              btn("开通", () => userForm(r, true))}
            {root &&
              r.id !== me.id &&
              r.state !== "deleting" &&
              btn(
                r.state === "active" ? "停用" : "启用",
                () =>
                  open({
                    title: "更改账户状态",
                    message:
                      r.username + " · 停用会撤销该账户的会话及待用邀请码。",
                    danger: true,
                    run: () =>
                      api("admin/accounts/" + r.id + "/status", "PUT", {
                        status: r.state === "active" ? "disabled" : "active",
                      }),
                  }),
                r.state === "active",
              )}
          </>
        );
      break;
    case "groups":
      columns = [
        ["name", "分组"],
        ["discount", "购买减免", (r) => r.discount / 100 + "%"],
        ["members", "成员数"],
      ];
      if (root) {
        add("新增分组", () => groupForm());
        actions = (r) => btn("编辑", () => groupForm(r));
      }
      break;
    case "online":
    case "invite":
      columns = operator
        ? [
            ["username", "指定用户"],
            ["email", "邮箱"],
            ["issued_by", "创建者"],
            ownStatus,
            when("created_at"),
            when("expires_at", "有效期至"),
          ]
        : [
            idCol,
            ...(admin
              ? ([
                  ["issuer", "邀请人"],
                  ["recipient", "受邀人"],
                ] as Col[])
              : []),
            ownStatus,
            when(),
            when("expires", "有效期至"),
            when("redeemed", "使用时间"),
          ];
      if (operator && write) add("定向邀请", invite);
      if (!admin && data.remaining > 0) add("创建邀请码", invite);
      if (admin && root && data.settings)
        add("邀请设置", invitationRules, false);
      if (!admin || write)
        actions = (r) =>
          r.status === "pending" && btn("撤销", () => revoke(r), true);
      above = operator ? null : admin ? (
        <Stats
          items={[
            ["近 7 天发码", data.issued, Send, "用户邀请码"],
            ["近 7 天注册", data.joined, Users, "使用用户邀请码"],
            ["待使用", data.pending, Clock, "当前有效"],
            [
              "个人每日上限",
              data.member_daily,
              Layers,
              "全站 " + data.settings?.instance_daily + " 个 / 日",
            ],
          ]}
        />
      ) : (
        <section className="card">
          <h2>今日可发 {data.remaining || 0} 个邀请码</h2>
          <p className="muted">
            {data.member_daily
              ? "每个邀请码仅供一个新用户注册，有效期 " +
                data.lifetime_days +
                " 天。"
              : "管理员尚未开放用户邀请。"}{" "}
            注册不会共享你的保险库。普通推广链接仍需配合邀请码使用。
          </p>
        </section>
      );
      break;
    case "plans":
      add("新建套餐", () => planForm());
      if (profile.subscription)
        add("新建节点包", () => planForm(undefined, true), false);
      columns = [
        ["name", "名称"],
        ...(profile.subscription
          ? [
              [
                "tier",
                "权益",
                (r: Row) =>
                  r.extra_nodes ? "节点 +" + r.extra_nodes : levels[r.tier],
              ] as Col,
            ]
          : []),
        price("price", "售价"),
        ["days", "有效天数"],
        ["vaults", "保险库上限", (r) => (r.extra_nodes ? "—" : r.vaults)],
        [
          "connections",
          "Web 中继并发",
          (r) => (r.extra_nodes ? "—" : r.connections),
        ],
        statusOn,
        ["description", "权益说明"],
      ];
      actions = (r) => btn("编辑", () => planForm(r));
      break;
    case "coupons":
    case "gifts": {
      const gift = page === "gifts";
      add(gift ? "生成礼品卡" : "创建优惠码", () =>
        doAct(
          gift ? "生成礼品卡" : "创建优惠码",
          "code",
          { kind: gift ? "gift" : "coupon" },
          [
            ...(gift
              ? []
              : [field("code", "优惠码"), field("count", "总次数", "int", 1)]),
            field("value", gift ? "面值（USD）" : "抵扣金额（USD）", "money"),
            field("days", "有效天数", "int", 30),
          ],
          gift
            ? "礼品卡完整卡号只显示一次。"
            : "领取后仅限购买套餐，每位用户限用一次。",
        ),
      );
      columns = [
        ["label", gift ? "卡号尾号" : "兑换码"],
        price("value", gift ? "面值" : "抵扣"),
        ["remaining", "剩余次数"],
        when("expires", "有效期至"),
        statusOn,
        when(),
      ];
      actions = (r) =>
        btn(r.active ? "停用" : "启用", () =>
          doAct(
            "变更兑换码状态",
            "toggle_code",
            { id: r.id, active: !r.active },
            [],
            r.label,
          ),
        );
      break;
    }
    case "orders":
      columns = [
        idCol,
        ...(admin ? [identityCol] : []),
        ["title", "商品"],
        price("price", "原价"),
        price("amount", "实付 / 应付"),
        ["channel", "支付渠道", (r) => label(r.channel)],
        status,
        when(),
        when("ends", "到期时间"),
      ];
      actions = orderActions;
      break;
    case "wallets":
      columns = [
        identityCol,
        price("balance", "余额"),
        price("earnings", "可用收益"),
        ["entries", "流水笔数"],
      ];
      actions = (r) =>
        btn("调整余额", () =>
          doAct(
            "调整余额 · " + r.username,
            "adjust",
            { id: r.id },
            [
              field("amount", "增减金额（USD，扣款填负数）", "signed"),
              note("调账依据"),
            ],
            "操作会写入资金流水。当前余额 " + money(r.balance),
            true,
          ),
        );
      break;
    case "wallet":
    case "finance":
      if (!admin) {
        if (s.stripe || s.channel)
          add("余额充值", () =>
            doAct(
              "创建充值订单",
              "recharge",
              {},
              [field("amount", "充值金额（USD）", "money")],
              "生成待付款订单后，请前往我的订单选择支付渠道。",
            ),
          );
        add(
          "兑换礼品卡",
          () => doAct("兑换礼品卡", "redeem", {}, [field("code", "礼品卡号")]),
          false,
        );
        if (s.transfer_enabled)
          add(
            "转账",
            () =>
              doAct(
                "转账给其他用户",
                "transfer",
                {},
                [
                  field("recipient", "收款用户名"),
                  field("amount", "转账金额（USD）", "money"),
                ],
                "请仔细核对用户名。转账即时到账。",
                true,
              ),
            false,
          );
        above = (
          <Stats
            items={[
              ["账户余额", money(profile.balance), Wallet, "可用于购买套餐"],
              ["可用收益", money(profile.earnings), Gift, "可转入余额"],
              ["待审核", money(profile.frozen), Clock, "佣金与奖励"],
              ["未完成订单", profile.unpaid, Layers, "包含待核款订单"],
            ]}
          />
        );
      }
      columns = [
        ...(admin ? [identityCol] : []),
        ["pocket", "账户", (r) => label(r.pocket)],
        kind,
        price("amount", "金额"),
        ["memo", "说明"],
        [
          "ref",
          "关联编号",
          (r) => (
            <span className="row-id">
              {short(r.ref)}
              <CopyButton value={r.ref} />
            </span>
          ),
        ],
        when(),
      ];
      break;
    case "reports":
      columns = [
        ["day", "下单日 UTC"],
        ["orders", "订单数"],
        ["paid_count", "已完成"],
        price("revenue", "套餐收入"),
        price("recharge", "充值"),
        price("refunds", "退款"),
      ];
      break;
    case "withdrawals":
      if (!admin) {
        if (s.withdrawal_enabled)
          add("申请提现", () =>
            doAct(
              "提交提现申请",
              "withdraw",
              {},
              [
                field("amount", "提现金额（USD）", "money"),
                field("destination", "收款渠道与收款账号"),
              ],
              "最低提现 " +
                money(s.minimum) +
                "。申请时扣除可用收益，驳回后退回。",
            ),
          );
        add(
          "转入余额",
          () =>
            doAct(
              "收益转余额",
              "collect",
              {},
              [field("amount", "转入金额（USD）", "money")],
              "转入后仅可作为账户余额使用。",
            ),
          false,
        );
        above = (
          <section className="card">
            <small>可用收益</small>
            <h1>{money(profile.earnings)}</h1>
            <p className="muted">
              {s.withdrawal_enabled
                ? "最低提现 " + money(s.minimum)
                : "暂未开放提现，可将收益转入账户余额。"}
            </p>
          </section>
        );
      }
      columns = [
        idCol,
        ...(admin ? [identityCol] : []),
        price("amount", "提现金额"),
        ["destination", "收款信息"],
        status,
        ["note", "回执 / 备注"],
        when(),
      ];
      if (admin)
        actions = (r) =>
          r.state === "pending" && (
            <>
              {btn("登记打款", () =>
                doAct(
                  "已线下打款",
                  "payout",
                  { id: r.id, approve: true },
                  [note("打款流水号")],
                  r.destination +
                    " · " +
                    money(r.amount) +
                    "，此操作仅登记已完成的线下打款。",
                  true,
                ),
              )}
              {btn(
                "驳回",
                () =>
                  doAct(
                    "驳回提现",
                    "payout",
                    { id: r.id, approve: false },
                    [note("原因")],
                    "将退回冻结的收益。",
                  ),
                true,
              )}
            </>
          );
      break;
    case "advertisers":
      columns = [
        identityCol,
        ["name", "主体"],
        ["contact", "联系方式"],
        ["description", "资源与渠道"],
        status,
        ["note", "审核意见"],
        when(),
      ];
      actions = (r) => (
        <>
          {btn("合作计划", () => open(adForm(r, s)))}
          {r.terms &&
            btn("恢复默认", () =>
              doAct(
                "恢复默认合作计划",
                "terms",
                { id: r.id, defaults: true },
                [],
                r.name,
              ),
            )}
          {["pending", "suspended"].includes(r.state) &&
            btn("通过", () =>
              doAct(
                "批准广告商",
                "decide",
                { id: r.id, state: "approved", previous: r.state },
                [note("审核意见", false)],
                r.name,
              ),
            )}
          {["pending", "approved"].includes(r.state) &&
            btn(
              r.state === "approved" ? "暂停" : "拒绝",
              () =>
                doAct(
                  "审核广告商",
                  "decide",
                  {
                    id: r.id,
                    state: r.state === "approved" ? "suspended" : "rejected",
                    previous: r.state,
                  },
                  [note("原因")],
                  r.name,
                  true,
                ),
              true,
            )}
        </>
      );
      break;
    case "links":
    case "aff":
    case "advertiser": {
      const ads = page === "advertiser";
      if (ads) {
        if (ad === "approved") {
          add("推广素材", () => go("materials"), false);
          add("注册奖励", () => go("rewards?tab=signup"), false);
          add("订单返佣", () => go("rewards?tab=order"), false);
          add("收益结算", () => go("withdrawals"), false);
        }
        if (!ad || ad === "rejected")
          add("申请合作", () =>
            doAct("申请成为广告商", "apply", {}, [
              field("name", "个人或企业名称"),
              field("contact", "联系方式"),
              field("description", "推广渠道与资源", "memo"),
            ]),
          );
        above = (
          <section className="card">
            <div className="panel-head">
              <h2>广告商合作计划</h2>
              {ad && <Badge state={ad} />}
            </div>
            <Terms profile={profile} />
            <p className="muted">
              {profile.decision ||
                "通过审核后可创建广告推广链接。注册和订单奖励需经审核后结算。"}
            </p>
          </section>
        );
      } else if (page === "aff")
        above = (
          <section className="card">
            <h2>邀请返佣 {s.aff_bps / 100}%</h2>
            <p className="muted">
              按新用户实付套餐金额计算，观察期 {s.hold_days}{" "}
              天。推广链接按最近一次有效点击归因，注册时无有效推广链接则归属邀请码发起人。
            </p>
          </section>
        );
      if (filter === "people") {
        columns = [
          identityCol,
          ["inviter", "邀请人"],
          kind,
          ["title", "来源名称"],
          ["channel", "渠道"],
          when("created", "注册时间"),
        ];
        break;
      }
      if (!ads || ad === "approved")
        add(
          admin && page === "links" ? "站点推广链接" : "创建推广链接",
          linkForm,
        );
      columns = [
        ["title", "推广名称"],
        ["id", "跟踪链接", (r) => copyUrl(r.id)],
        ...(admin ? [identityCol] : []),
        kind,
        ["channel", "渠道"],
        [
          "landing",
          "落地页",
          (r) =>
            landings.find(([url]) => url === r.landing)?.[1] || "工作区登录",
        ],
        ["clicks", "点击"],
        ["registrations", "注册"],
        ["orders", "成交"],
        price("revenue", "成交金额"),
        statusOn,
      ];
      actions = (r) => (
        <>
          {admin &&
            btn("落地页", () =>
              doAct(
                "配置落地页",
                "landing",
                { id: r.id },
                [select("landing", "落地页", landings, r.landing)],
                r.title,
              ),
            )}
          {btn("复制链接", () =>
            open({
              title: r.title,
              extra: <Secret value={location.origin + "/r/" + r.id} />,
            }),
          )}
          {(admin || r.active !== 2) &&
            btn(r.active === 1 ? "停用" : "启用", () =>
              doAct(
                "变更链接状态",
                admin ? "admin_link" : "toggle_link",
                { id: r.id, active: r.active !== 1 },
                [],
                r.title,
              ),
            )}
        </>
      );
      break;
    }
    case "rewards":
      columns = [
        ...(admin ? [identityCol] : []),
        ["source", "来源", (r) => label(r.source)],
        kind,
        [
          "ref",
          "关联记录",
          (r) =>
            r.ref ? (
              <span className="row-id">
                {short(r.ref)}
                <CopyButton value={r.ref} />
              </span>
            ) : (
              "—"
            ),
        ],
        price("amount", "收益"),
        status,
        when("release_at", "可审核时间"),
        when(),
      ];
      if (admin)
        actions = (r) =>
          r.state === "pending" && (
            <>
              {r.release_at <= Date.now() / 1000 &&
                btn("入账", () =>
                  doAct(
                    "批准佣金",
                    "reward",
                    { id: r.id, approve: true },
                    [],
                    r.username + " · " + money(r.amount),
                  ),
                )}
              {btn(
                "拒绝",
                () =>
                  doAct(
                    "拒绝发放",
                    "reward",
                    { id: r.id, approve: false },
                    [],
                    r.username + " · " + money(r.amount),
                    true,
                  ),
                true,
              )}
            </>
          );
      break;
    case "tickets":
      if (!admin)
        add("提交工单", () =>
          doAct(
            "提交工单",
            "ticket",
            {},
            [field("title", "标题"), field("body", "详细描述", "memo")],
            "请勿提交密码、私钥或令牌。",
          ),
        );
      columns = [
        idCol,
        ...(admin ? [identityCol] : []),
        ["title", "主题"],
        status,
        ["replies", "消息数"],
        when("updated", "最后活动"),
      ];
      actions = (r) => (
        <>
          {btn("查看", () => ticket(r))}
          {r.state !== "closed" &&
            (!admin || write) &&
            btn("关闭", () =>
              doAct(
                "关闭工单",
                admin ? "staff_close" : "close",
                { id: r.id },
                [],
                r.title,
              ),
            )}
        </>
      );
      break;
    case "content":
      if (admin) {
        add("新建内容", () => publish());
        columns = [["title", "标题"], kind, statusOn, when()];
        actions = (r) => btn("编辑", () => publish(r));
      }
      break;
    case "audit-log":
      columns = [
        identityCol,
        ["action", "操作", (r) => label(r.action)],
        ["target", "关联对象"],
        when(),
      ];
      break;
  }
  const pick = (v: string) => {
    jump(0);
    search("");
    choose(v);
  };
  useEffect(() => {
    const value = new URLSearchParams(location.search).get("tab");
    if (value && tabs[page]?.some((x) => x[0] === value)) choose(value);
  }, [page]);
  if (local)
    return (
      <Settings
        mode={page}
        s={s}
        edit={() =>
          doAct(
            "编辑设置",
            "settings",
            {
              ...s,
              transfer_enabled: !!s.transfer_enabled,
              withdrawal_enabled: !!s.withdrawal_enabled,
            },
            settingsFields(s, page),
            "修改将对后续交易生效。",
          )
        }
      />
    );
  if (failure)
    return (
      <section className="card">
        <p className="warn">{failure}</p>
        <button className="secondary" onClick={refresh}>
          重试
        </button>
      </section>
    );
  if (!result) return <div className="loading">正在载入…</div>;
  if (!page)
    return admin ? (
      <Dashboard data={data} go={go} />
    ) : (
      <Member
        me={me}
        go={go}
        posts={rows.filter((r) => r.kind === "ad" || r.kind === "notice")}
      />
    );
  if (managed.includes(page))
    return (
      <Managed
        page={page}
        rows={rows}
        me={me}
        admin={admin}
        open={open}
        offset={offset}
        jump={jump}
        more={!!data.more}
      />
    );
  if (page === "store")
    return (
      <Pricing
        open={open}
        rows={rows}
        me={me}
        buy={(r) =>
          doAct(
            "确认下单 · " + r.name,
            "plan",
            { plan: r.id },
            [field("code", "优惠码（选填）", "text", undefined, true)],
            money(afterDiscount(r.price, profile.discount)) +
              " / " +
              r.days +
              " 天 · " +
              r.vaults +
              " 个保险库 · " +
              r.connections +
              " 路 Web 中继。优惠码抵扣后请核对订单金额。同档续费顺延，不自动扣费。",
          )
        }
      />
    );
  const cards = !admin && (page === "materials" || page === "content");
  return (
    <>
      <div className="toolbar">
        {tabs[page] && (
          <Tabs options={tabs[page]} value={filter} onChange={pick} />
        )}
        <span className="spacer" />
        {tools}
      </div>
      {above}
      <section className={cards ? "" : "card listing"} aria-busy={loading}>
        {!operator && page !== "invite" && (
          <div className="find-row">
            <Finder
              search={q}
              submit={(s) => {
                jump(0);
                search(s);
              }}
            />
            {loading && <small>更新中…</small>}
          </div>
        )}
        {cards ? (
          <Posts rows={rows} />
        ) : (
          <Table
            title={page}
            cols={columns}
            rows={rows}
            actions={actions}
            exportable={admin && !isInvite}
          />
        )}
        <Pager
          size={isInvite ? 20 : 50}
          offset={offset}
          more={
            operator ? data.total > offset + 20 : (data.has_more ?? data.more)
          }
          change={jump}
        />
      </section>
    </>
  );
}
export function Secret({ value }: { value: string }) {
  return (
    <div className="secret">
      <code>{value}</code>
      <CopyButton value={value} />
    </div>
  );
}
