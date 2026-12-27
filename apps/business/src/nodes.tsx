import type { ReactNode } from "react";
import { Server, ArrowRight, ShieldCheck, Network, Users } from "lucide-react";
import { type Me, type Row, act } from "./api";
import {
  type Form,
  type Field,
  type Col,
  field,
  select,
  btn,
  when,
  fmt,
  identityCol,
  Table,
  Pager,
  Badge,
  CopyButton,
  status,
  money,
} from "./ui";
import { Stats } from "./overview";
import { afterDiscount } from "./amount.mjs";

export const managed = [
  "nodes",
  "seats",
  "resources",
  "tokens",
  "checks",
  "events",
];
export const levels = ["Free", "Basic", "Pro", "Business"];
const nodeLimits = [0, 1, 5, 20];
const resourceNames: Record<string, string> = {
  jump: "区域云跳板",
  vm: "云端 VM",
  mcp: "专属 MCP 服务",
  automation: "专属自动化服务",
};
const record = (text: string) => (
  <span className="row-id">
    <code>{text}</code>
    <CopyButton value={text} />
  </span>
);
const icon = <ShieldCheck size={16} />;
function upgrade(level: string) {
  return (
    <a className="primary" href="/user/store">
      选购 {level}
      <ArrowRight size={14} />
    </a>
  );
}

export function Entitlements({ tier }: { tier: number }) {
  return (
    <>
      <p>
        {icon} {nodeLimits[tier]} 台 Headless 节点
        {tier === 3 ? "，团队共用" : ""}
      </p>
      <p>{icon} 跨设备互联与 Web SSH</p>
      {tier >= 2 && (
        <>
          <p>{icon} 云端 SSH、定时巡检与只读 MCP</p>
          <p>{icon} 可申请云跳板、VM，另行交付</p>
        </>
      )}
      {tier === 3 && (
        <>
          <p>{icon} 3 人席位与团队终端协作</p>
          <p>{icon} 共享入口、MCP 审批与审计</p>
        </>
      )}
    </>
  );
}
export function Packs({
  rows,
  me,
  open,
}: {
  rows: Row[];
  me: Me;
  open: (f: Form) => void;
}) {
  const a = me.profile.subscription;
  if (!a || !rows.length) return null;
  return (
    <section className="card">
      <div className="panel-head">
        <h2>加购 Headless 节点</h2>
        <small>
          已占用 {a.used} / {a.nodes} 台
        </small>
      </div>
      <p className="muted">
        {a.seat
          ? "请由团队订阅持有人加购。"
          : "只增加自有 Linux 连接来源的名额，不含云服务器。需要有效的 Basic 或更高套餐。加购包独立计时，可叠加，到期不自动续费。"}
      </p>
      <div className="packs">
        {rows.map((r) => (
          <div key={r.id}>
            <Server size={17} />
            <b>+{r.extra_nodes} 台</b>
            <span>
              {money(afterDiscount(r.price, me.profile.discount))} / {r.days} 天
            </span>
            <button
              className="secondary"
              disabled={!a.headless || a.seat}
              onClick={() =>
                open({
                  title: "加购 " + r.extra_nodes + " 台节点",
                  message:
                    money(afterDiscount(r.price, me.profile.discount)) +
                    " · " +
                    r.days +
                    " 天。主套餐失效会暂停权益，加购包计时不暂停。",
                  fields: [field("code", "优惠码（选填）", "text", "", true)],
                  run: (x, request) =>
                    act("plan", { plan: r.id, ...x }, request),
                })
              }
            >
              加购
            </button>
          </div>
        ))}
      </div>
    </section>
  );
}
interface ManagedProps {
  me: Me;
  page: string;
  rows: Row[];
  admin: boolean;
  open: (form: Form) => void;
  offset: number;
  jump: (n: number) => void;
  more: boolean;
}
export function Managed({
  me,
  page,
  rows,
  admin,
  open,
  offset,
  jump,
  more,
}: ManagedProps) {
  const a = me.profile.subscription;
  if (!a)
    return <section className="card">当前实例未启用商业套餐控制。</section>;
  const host = location.origin;
  function launch(
    title: string,
    action: string,
    id: string,
    message: string,
    fields: Field[] = [],
    danger = false,
  ) {
    open({
      title,
      message,
      fields,
      danger,
      run: (body, request) => act(action, { ...body, id }, request),
    });
  }
  const own = (r: Row) => r.owner === me.id;
  let columns: Col[] = [],
    actions: ((r: Row) => ReactNode) | undefined,
    text = "",
    title = "",
    tools: ReactNode,
    footer: ReactNode;
  const user: Col[] = admin ? [identityCol] : [];
  if (page === "nodes") {
    title = admin ? "全站远程节点" : "我的 Headless 节点";
    text = admin
      ? "显示通过设备码登录并发布过远程访问的 Linux 设备。暂停会断开该设备的远程连接。"
      : "仅在 Linux 上启用远程访问后占用名额。离线保留名额，暂停可释放。主机列表、个人电脑和本地 MCP 不计入 Headless 数量。";
    tools =
      !admin &&
      (a.headless ? (
        <a className="secondary" href="/user/store">
          管理套餐
        </a>
      ) : (
        upgrade("Basic")
      ));
    columns = [
      [
        "name",
        "节点",
        (r) => (
          <>
            <b>{r.name}</b>
            <small>
              {r.platform || "Linux"} · {r.version || "—"}
            </small>
          </>
        ),
      ],
      ...user,
      ["state", "授权", (r) => <Badge state={r.state} />],
      [
        "online",
        "连接",
        (r) => (
          <Badge
            state={r.online ? (r.accepting ? "online" : "standby") : "offline"}
          />
        ),
      ],
      [
        "endpoint",
        "共享 SSH 入口",
        (r) => (r.endpoint ? record(r.endpoint) : "—"),
      ],
      when("last_online_at", "上次在线"),
      when("registered", "登记时间"),
    ];
    actions = (r) =>
      admin ? (
        r.state === "active" &&
        btn("暂停", () =>
          launch("暂停远程访问", "admin_node_pause", r.id, r.name, [], true),
        )
      ) : own(r) ? (
        <>
          {r.paused
            ? btn("恢复", () =>
                launch(
                  "恢复名额",
                  "node_resume",
                  r.id,
                  "恢复后在目标机重新启动远程访问。",
                ),
              )
            : btn("暂停", () =>
                launch(
                  "暂停节点",
                  "node_pause",
                  r.id,
                  "断开该节点的远程连接并释放额度。",
                  [],
                  true,
                ),
              )}
          {a.cloud &&
            r.state === "active" &&
            btn("巡检", () =>
              launch(
                "设置定时巡检",
                "check_set",
                r.id,
                r.name + " · 定时检查节点是否在线并接受连接。",
                [field("minutes", "间隔分钟数（5–1440）", "int", 15)],
              ),
            )}
          {r.endpoint
            ? btn("取消共享", () =>
                launch("移除 SSH 入口", "node_unshare", r.id, r.name),
              )
            : a.team &&
              r.state === "active" &&
              btn("共享入口", () =>
                launch(
                  "发布团队 SSH 入口",
                  "node_share",
                  r.id,
                  "只共享地址和端口。成员仍需能到达该主机且拥有独立的 SSH 登录权限。请勿填写账号、密码或密钥。",
                  [
                    field(
                      "endpoint",
                      "SSH 地址，例如 ssh://office.example.com:22",
                    ),
                  ],
                ),
              )}
          {btn(
            "解绑",
            () =>
              launch(
                "解绑 " + r.name,
                "node_revoke",
                r.id,
                "此操作会撤销 Linux 的设备授权、结束会话并移除巡检。再次使用需要重新登录。",
                [],
                true,
              ),
            true,
          )}
        </>
      ) : (
        <small>团队共享</small>
      );
    if (!admin)
      footer = (
        <section className="card">
          <h2>在 Linux 上接入</h2>
          <p className="muted">
            按设备架构下载工具包并核对
            SHA-256。解压后，在目标机逐行执行。登录时请在工作区批准设备码，PIN
            只由目标机验证。
          </p>
          <div className="actions">
            {["amd64", "arm64"].map((arch) => {
              const file = "atermius-mcp-linux-20261227.1-" + arch + ".tar.gz";
              return (
                <span key={arch} className="row-id">
                  <a
                    className="secondary"
                    href={"/business/linux/" + file}
                    download
                  >
                    Linux {arch}
                  </a>
                  <a
                    className="link"
                    href={"/business/linux/" + file + ".sha256"}
                    download
                  >
                    SHA-256
                  </a>
                </span>
              );
            })}
          </div>
          <pre className="cli">
            {"atermius-mcp-linux account login --server " +
              host +
              "\natermius-mcp-linux remote-access pin set\natermius-mcp-linux remote-access run --name my-linux"}
          </pre>
          <p className="muted">
            独立 SSH 和本地 MCP
            可免费使用，无需登录。停用设备后先在这里恢复，再重启 remote-access。
          </p>
        </section>
      );
  } else if (page === "seats") {
    title = "Business 团队席位";
    text =
      "含持有人共 3 人。待接受的邀请会预占席位。席位提供套餐权益，组织、保险库及目标设备的访问仍需单独授权。";
    tools = !a.team
      ? upgrade("Business")
      : !a.seat && (
          <button
            className="primary"
            disabled={a.assigned >= 2}
            onClick={() =>
              launch(
                "分配席位",
                "seat_invite",
                "",
                "邀请已有账户，对方接受后共享团队的 Headless 额度。",
                [field("username", "对方的完整用户名")],
              )
            }
          >
            邀请成员
          </button>
        );
    columns = [
      ["sponsor_name", "订阅持有人"],
      ["member_name", "成员"],
      status,
      when("created", "邀请时间"),
      when("accepted", "加入时间"),
    ];
    actions = (r) => (
      <>
        {r.member === me.id &&
          !r.accepted &&
          btn("接受", () =>
            launch(
              "加入团队",
              "seat_accept",
              r.id,
              "接受来自 " + r.sponsor_name + " 的席位，使用团队节点池。",
            ),
          )}
        {btn(
          r.member === me.id
            ? r.accepted
              ? "退出"
              : "拒绝"
            : r.accepted
              ? "移除"
              : "撤回",
          () =>
            launch(
              "解除席位关系",
              "seat_remove",
              r.id,
              "终止共享订阅权益及团队 MCP 令牌。组织与保险库权限需另行管理。",
              [],
              true,
            ),
          true,
        )}
      </>
    );
  } else if (page === "resources") {
    title = "云资源交付";
    text =
      "区域跳板、云端 VM 和专属服务须人工确认地区、费用及容量后交付。申请不扣款，不自动创建实例。入口仅填写不含凭据的 SSH 或 HTTPS 地址。";
    tools =
      !admin &&
      (a.cloud ? (
        <button
          className="primary"
          onClick={() =>
            launch(
              "申请云资源",
              "resource_request",
              "",
              "可申请最多 5 个区域跳板。独享跳板参考价 USD 5/月起，独享 IPv4 参考价 USD 2/月，需在备注中说明。申请不直接扣费。",
              [
                select("kind", "资源类型", Object.entries(resourceNames)),
                field("name", "资源名称"),
                field("region", "期望地区"),
                field("note", "需求说明（不要填写凭据）", "text", "", true),
              ],
            )
          }
        >
          申请资源
        </button>
      ) : (
        upgrade("Pro")
      ));
    columns = [
      ...user,
      ["kind", "类型", (r) => resourceNames[r.kind]],
      ["name", "资源"],
      ["region", "地区"],
      status,
      ["endpoint", "入口", (r) => (r.endpoint ? record(r.endpoint) : "—")],
      ["note", "说明"],
      when("updated", "更新时间"),
    ];
    function decide(r: Row, next: string) {
      const activation = next === "active";
      open({
        title: activation
          ? "登记已交付资源"
          : next === "closed"
            ? "登记资源已回收"
            : "拒绝申请",
        message: activation
          ? "请先在资源提供方完成开通并核实访问权限。"
          : "外部资源需单独停止，此处只更新交付记录。",
        fields: [
          ...(activation
            ? [
                field(
                  "endpoint",
                  ["vm", "jump"].includes(r.kind)
                    ? "SSH 地址（ssh://域名:端口）"
                    : "HTTPS 地址",
                ),
              ]
            : []),
          field("note", "给用户的说明", "text", "", true),
        ],
        run: (v, request) =>
          act("resource_decide", { id: r.id, state: next, ...v }, request),
      });
    }
    actions = (r) =>
      admin ? (
        r.state === "requested" ? (
          <>
            {btn("交付", () => decide(r, "active"))}
            {btn("拒绝", () => decide(r, "rejected"), true)}
          </>
        ) : (
          ["active", "expired"].includes(r.state) &&
          btn("已回收", () => decide(r, "closed"))
        )
      ) : (
        r.state === "requested" &&
        btn("取消", () => launch("取消申请", "resource_cancel", r.id, r.name))
      );
  } else if (page === "tokens") {
    title = "云端 MCP · 只读";
    text =
      "支持 nodes_list 和 node_checks。令牌不能登录账户、获取保险库凭据或执行命令。个人令牌只读本人节点，团队令牌只读主动发布的团队节点，成员申请须经持有人审批。";
    tools = a.cloud ? (
      <button
        className="primary"
        onClick={() =>
          open({
            title: "生成只读令牌",
            message: "令牌只显示一次，每个账户最多保留 5 个有效令牌。",
            fields: [
              field("label", "用途"),
              field("days", "有效天数（1–90）", "int", 30),
              ...(a.team
                ? [
                    select("scope", "范围", [
                      ["private", "个人节点"],
                      ["team", "团队已共享节点"],
                    ]),
                  ]
                : []),
            ],
            run: (v, request) =>
              act(
                "token_issue",
                { label: v.label, days: v.days, team: v.scope === "team" },
                request,
              ),
          })
        }
      >
        新建令牌
      </button>
    ) : (
      upgrade("Pro")
    );
    columns = [
      ["label", "用途"],
      identityCol,
      ["team", "范围", (r) => (r.team ? "团队" : "个人")],
      status,
      when("expires", "到期时间"),
      when("last_used", "最近使用"),
    ];
    actions = (r) => (
      <>
        {r.team === me.id &&
          r.state === "pending" &&
          btn("批准", () =>
            launch(
              "批准团队 MCP",
              "token_approve",
              r.id,
              r.username + " · " + r.label,
            ),
          )}
        {btn(
          "撤销",
          () =>
            launch(
              "撤销令牌",
              "token_remove",
              r.id,
              "撤销后不能恢复。",
              [],
              true,
            ),
          true,
        )}
      </>
    );
    footer = (
      <section className="card">
        <h2>MCP 服务地址</h2>
        <p>{record(host + "/api/v1/business/mcp")}</p>
        <p className="muted">
          客户端选择 Streamable HTTP，使用 Authorization Bearer
          认证。不要把令牌写进 URL。
        </p>
      </section>
    );
  } else if (page === "checks") {
    title = "定时在线巡检";
    text =
      "从节点列表选择巡检，服务端每 30 秒领取到期任务。连续失败表示节点离线或暂不接受连接，状态变化记录在运行日志。";
    tools = a.cloud ? (
      <a className="primary" href="/user/nodes">
        选择节点
      </a>
    ) : (
      upgrade("Pro")
    );
    columns = [
      ["name", "节点"],
      ["minutes", "间隔（分钟）"],
      status,
      ["failures", "连续失败"],
      when("last_run", "最近检查"),
      when("next_at", "下次检查"),
    ];
    actions = (r) => (
      <>
        {a.cloud &&
          btn("立即排队", () =>
            launch("安排下一轮检查", "check_now", r.id, r.name),
          )}
        {btn(
          "移除",
          () => launch("移除巡检", "check_remove", r.id, r.name, [], true),
          true,
        )}
      </>
    );
  } else {
    title = "运行日志";
    text =
      "保留最近 200 条巡检状态变化与 MCP 工具调用。团队令牌的调用也会记录到订阅持有人的日志。";
    columns = [
      when(),
      ["agent", "节点 ID / 令牌用途"],
      [
        "action",
        "操作",
        (r) => (r.action === "node_check" ? "在线巡检" : r.action),
      ],
      ["result", "结果", (r) => <Badge state={r.result} />],
    ];
  }
  return (
    <>
      {!admin && (
        <Stats
          items={[
            [
              a.seat ? "团队成员" : "当前套餐",
              a.name,
              ShieldCheck,
              a.until ? "有效至 " + fmt(a.until) : "个人基础账户",
            ],
            [
              "Headless 节点",
              a.used + " / " + a.nodes,
              Server,
              a.team ? "团队共用" : "已占用 / 总名额",
            ],
            ["Web 中继", a.connections, Network, "并发连接上限"],
            [
              "团队席位",
              a.team ? a.assigned + 1 + " / 3" : "—",
              Users,
              "含待接受的邀请",
            ],
          ]}
        />
      )}
      <section className="card">
        <div className="panel-head">
          <h2>{title}</h2>
          {tools}
        </div>
        <p className="muted">{text}</p>
      </section>
      <section className="card listing">
        <Table rows={rows} cols={columns} actions={actions} title={page} />
        <Pager offset={offset} more={more} change={jump} />
      </section>
      {footer}
    </>
  );
}
