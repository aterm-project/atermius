import React, { useRef, useState, useEffect, type ReactNode } from "react";
import {
  ChevronLeft,
  ChevronRight,
  Copy,
  Inbox,
  Search,
  X,
  ArrowRight,
  Download,
  TerminalSquare,
  ShieldCheck,
  RefreshCw,
  Check,
} from "lucide-react";
import { fixed, currency, sheetCell } from "./amount.mjs";
import { type Row } from "./api";
import { badges, labels } from "./navigation";
export const money = (v: number) => currency(Number(v || 0));
export const fmt = (value: string | number | undefined) =>
  value
    ? new Date(typeof value === "number" ? value * 1000 : value).toLocaleString(
        "zh-CN",
        {
          year: "numeric",
          month: "2-digit",
          day: "2-digit",
          hour: "2-digit",
          minute: "2-digit",
          hour12: false,
        },
      )
    : "—";
export const short = (v: string) => v?.slice(0, 10) || "—";
export const label = (v: string) => labels[v] || v || "—";
export function Badge({ state }: { state: string }) {
  return <span className={"badge " + state}>{badges[state] || state}</span>;
}
export const active = (v: number) => (
  <Badge state={v === 1 ? "enabled" : v === 2 ? "suspended" : "disabled"} />
);
export function CopyButton({ value }: { value: string }) {
  const [copied, set] = useState(false);
  return (
    <button
      type="button"
      className="icon"
      title="复制"
      aria-label="复制"
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(value);
          set(true);
          setTimeout(() => set(false), 1600);
        } catch {
          prompt("请复制", value);
        }
      }}
    >
      {copied ? <Check size={15} /> : <Copy size={14} />}
    </button>
  );
}
export function Brand() {
  return (
    <div className="brand">
      <span className="mark">
        <TerminalSquare size={23} strokeWidth={2} />
      </span>
      Atermius
    </div>
  );
}
export function Gate({
  admin,
  denied,
  failed,
}: {
  admin: boolean;
  denied?: boolean;
  failed?: boolean;
}) {
  const page = admin ? "管理后台" : "用户中心";
  return (
    <section className="gate">
      <div className="passport">
        <Brand />
        <div className="gate-art" aria-hidden>
          <div className="rings" />
          <ShieldCheck size={48} />
        </div>
        <h1>
          {failed ? "暂时无法连接" : denied ? "此账户没有管理权限" : page}
        </h1>
        <p>
          {failed
            ? "请检查网络后重试。"
            : denied
              ? "请使用已获授权的账户进入，或返回用户中心。"
              : "请通过 Atermius 工作区登录并解锁。" +
                page +
                "会使用当前账户继续。"}
        </p>
        <a
          className="primary large"
          href={
            failed
              ? location.href
              : denied
                ? "/user"
                : "/?portal=" +
                  encodeURIComponent(location.pathname.replace(/\/$/, ""))
          }
        >
          {failed ? "重新连接" : denied ? "打开用户中心" : "使用 Atermius 登录"}{" "}
          <ArrowRight size={18} />
        </a>
        <a href="/" className="gate-back">
          返回工作区
        </a>
      </div>
    </section>
  );
}
export function Empty({ text = "暂无记录" }: { text?: string }) {
  return (
    <div className="empty">
      <Inbox size={30} />
      {text}
    </div>
  );
}
export type Col = [string, string, (undefined | ((item: Row) => ReactNode))?];
export const price = (field: string, title: string): Col => [
  field,
  title,
  (r) => <b className="number">{money(r[field])}</b>,
];
export const when = (key = "created", title = "创建时间"): Col => [
  key,
  title,
  (r) => fmt(r[key]),
];
export const kind: Col = ["kind", "类型", (r) => label(r.kind)];
export const status: Col = ["state", "状态", (r) => <Badge state={r.state} />];
export const identityCol: Col = [
  "username",
  "用户",
  (r) => <b>{r.username || "已注销"}</b>,
];
export const statusOn: Col = ["active", "状态", (r) => active(r.active)];
export const idCol: Col = [
  "id",
  "编号",
  (r) => (
    <span className="row-id">
      <code title={r.id}>{short(r.id)}</code>
      <CopyButton value={r.id} />
    </span>
  ),
];
export const btn = (title: string, action: () => void, red = false) => (
  <button key={title} className={"link " + (red ? "red" : "")} onClick={action}>
    {title}
  </button>
);
function csv(rows: Row[], cols: Col[], title: string) {
  const sheet = [
    cols.map((c) => c[1]),
    ...rows.map((row) =>
      cols.map(([key]) => {
        const v = row[key];
        if (v == null) return "";
        if (
          [
            "amount",
            "price",
            "value",
            "balance",
            "earnings",
            "refunds",
            "revenue",
            "recharge",
          ].includes(key)
        )
          return (Number(v) / 100).toFixed(2);
        if (
          [
            "created",
            "updated",
            "expires",
            "ends",
            "release_at",
            "registered",
          ].includes(key)
        )
          return fmt(v);
        return v;
      }),
    ),
  ]
    .map((line) => line.map(sheetCell).join(","))
    .join("\r\n");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(
    new Blob(["\uFEFF" + sheet], { type: "text/csv;charset=utf-8" }),
  );
  a.download = title + ".csv";
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}
export function Table({
  rows,
  cols,
  actions,
  title,
  exportable = false,
}: {
  rows: Row[];
  cols: Col[];
  actions?: (r: Row) => ReactNode;
  title: string;
  exportable?: boolean;
}) {
  return (
    <>
      {!rows.length ? (
        <Empty />
      ) : (
        <>
          <div className="scroll">
            <table aria-label={title}>
              <thead>
                <tr>
                  {cols.map((c) => (
                    <th key={c[0]}>{c[1]}</th>
                  ))}
                  {actions && <th>操作</th>}
                </tr>
              </thead>
              <tbody>
                {rows.map((r, i) => (
                  <tr key={r.id ?? r.day ?? i}>
                    {cols.map(([key, , render]) => (
                      <td key={key}>{render ? render(r) : (r[key] ?? "—")}</td>
                    ))}
                    {actions && (
                      <td>
                        <div className="actions">{actions(r)}</div>
                      </td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {exportable && (
            <div className="row-export">
              <button className="link" onClick={() => csv(rows, cols, title)}>
                <Download size={14} />
                导出本页 CSV
              </button>
            </div>
          )}
        </>
      )}
    </>
  );
}
export function Pager({
  offset,
  more,
  change,
  size = 50,
}: {
  offset: number;
  more: boolean;
  change: (n: number) => void;
  size?: number;
}) {
  return more || offset ? (
    <div className="pager">
      <button
        disabled={!offset}
        aria-label="上一页"
        onClick={() => change(offset - size)}
      >
        <ChevronLeft size={15} />
      </button>
      第 {offset / size + 1} 页
      <button
        disabled={!more}
        aria-label="下一页"
        onClick={() => change(offset + size)}
      >
        <ChevronRight size={15} />
      </button>
    </div>
  ) : null;
}
export function Finder({
  search,
  submit,
}: {
  search: string;
  submit: (s: string) => void;
}) {
  const [value, set] = useState(search);
  useEffect(() => set(search), [search]);
  return (
    <form
      className="finder"
      onSubmit={(e) => {
        e.preventDefault();
        submit(value.trim());
      }}
    >
      <Search size={16} />
      <input
        placeholder="搜索当前列表"
        aria-label="搜索当前列表"
        value={value}
        onChange={(e) => set(e.target.value)}
        maxLength={100}
      />
      {value && (
        <button
          type="button"
          className="icon"
          onClick={() => {
            set("");
            submit("");
          }}
        >
          <X size={14} />
        </button>
      )}
      <button className="go">搜索</button>
    </form>
  );
}
export type Field = {
  name: string;
  label: string;
  type?:
    | "text"
    | "money"
    | "signed"
    | "percent"
    | "int"
    | "memo"
    | "select"
    | "check"
    | "url";
  optional?: boolean;
  initial?: any;
  options?: [string, string][];
  max?: number;
  hint?: string;
};
export type Form = {
  title: string;
  fields?: Field[];
  message?: string;
  confirm?: string;
  danger?: boolean;
  run?: (data: Row, request: string) => Promise<Row | void>;
  extra?: ReactNode;
  stay?: boolean;
};
export const field = (
  name: string,
  label: string,
  type: Field["type"] = "text",
  initial?: any,
  optional = false,
): Field => ({ name, label, type, initial, optional });
export const select = (
  name: string,
  label: string,
  options: [string, string][],
  initial?: string,
): Field => ({ name, label, type: "select", initial, options });
export const bool = (name: string, label: string, on = true) =>
  field(name, label, "check", on);
export function Modal({
  form,
  onClose,
  done,
}: {
  form: Form;
  onClose: () => void;
  done: (result: Row) => void;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const [busy, busySet] = useState(false),
    [error, show] = useState("");
  const request = useRef(crypto.randomUUID());
  useEffect(() => {
    const d = ref.current!;
    d.showModal();
    return () => d.close();
  }, []);
  async function send(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy) return;
    const data = new FormData(e.currentTarget);
    try {
      const body: Row = {};
      for (const f of form.fields ?? []) {
        const v = String(data.get(f.name) ?? "").trim();
        if (f.type === "check") {
          body[f.name] = data.has(f.name);
          continue;
        }
        if (!v && !f.optional) throw Error("请填写" + f.label);
        if (f.type === "int" && !/^\d+$/.test(v)) throw Error("请填写非负整数");
        body[f.name] = ["money", "signed", "percent"].includes(f.type || "")
          ? fixed(v, f.type === "signed")
          : f.type === "int"
            ? Number(v)
            : v;
      }
      busySet(true);
      show("");
      const result = await form.run?.(body, request.current);
      done(result || {});
    } catch (e) {
      show((e as Error).message);
      busySet(false);
    }
  }
  return (
    <dialog
      ref={ref}
      onCancel={(e) => {
        e.preventDefault();
        if (!busy) onClose();
      }}
      aria-label={form.title}
    >
      <form onSubmit={send}>
        <header>
          <h2>{form.title}</h2>
          <button
            type="button"
            className="icon"
            disabled={busy}
            onClick={onClose}
            aria-label="关闭"
          >
            <X size={19} />
          </button>
        </header>
        <section className="form-main">
          {form.message && <p className="message">{form.message}</p>}
          {form.extra}
          {(form.fields || []).map((f) => (
            <label
              className={f.type === "check" ? "check" : "field"}
              key={f.name}
            >
              {f.type === "check" ? (
                <input
                  type="checkbox"
                  name={f.name}
                  defaultChecked={!!f.initial}
                />
              ) : null}
              {f.label}
              {f.type === "check" ? null : f.type === "select" ? (
                <select
                  name={f.name}
                  defaultValue={f.initial}
                  required={!f.optional}
                >
                  {f.options?.map(([id, name]) => (
                    <option key={id} value={id}>
                      {name}
                    </option>
                  ))}
                </select>
              ) : f.type === "memo" ? (
                <textarea
                  name={f.name}
                  maxLength={f.max ?? 4000}
                  rows={4}
                  defaultValue={f.initial}
                  required={!f.optional}
                />
              ) : (
                <input
                  name={f.name}
                  type={f.type === "url" ? "url" : "text"}
                  inputMode={
                    ["percent", "money", "signed", "int"].includes(f.type ?? "")
                      ? "decimal"
                      : undefined
                  }
                  autoComplete="off"
                  defaultValue={f.initial ?? ""}
                  required={!f.optional}
                  maxLength={f.max ?? 320}
                />
              )}
              {f.hint && <small>{f.hint}</small>}
            </label>
          ))}
          {error && (
            <p className="warn" role="alert">
              {error}
            </p>
          )}
        </section>
        <footer>
          <button
            type="button"
            className="secondary"
            disabled={busy}
            onClick={onClose}
          >
            {form.run ? "取消" : "关闭"}
          </button>
          {form.run && (
            <button
              disabled={busy}
              className={form.danger ? "danger" : "primary"}
            >
              {busy ? <RefreshCw className="spin" size={15} /> : null}
              {form.confirm || "确认"}
            </button>
          )}
        </footer>
      </form>
    </dialog>
  );
}
