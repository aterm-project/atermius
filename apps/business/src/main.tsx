import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  Moon,
  Sun,
  ChevronRight,
  RefreshCw,
  LogOut,
  Shield,
  ArrowUpRight,
  Menu,
  X,
  CircleCheck,
  LayoutGrid,
  ArrowRightLeft,
} from "lucide-react";
import { adminNav, memberNav, type Group } from "./navigation";
import { api, identity, ApiError, type Row, type Me } from "./api";
import { Brand, Gate, Modal, money, type Form } from "./ui";
import { managed } from "./nodes";
import { Page, Secret } from "./pages";
import "./styles.css";

const admin = location.pathname.startsWith("/admin");
const prefix = admin ? "/admin" : "/user";
const path = () =>
  location.pathname.slice(prefix.length).replace(/^\/+|\/+$/g, "");
const all = admin ? adminNav : memberNav;
const rememberedTheme = () =>
  localStorage.getItem("business-scheme") || "light";
const next = (p: string) => prefix + (p ? "/" + p : "");
function App() {
  const [me, setMe] = useState<Me>(),
    [status, setStatus] = useState("loading");
  const [tab, show] = useState(path()),
    [mobile, toggle] = useState(false);
  const [theme, tint] = useState(rememberedTheme),
    [reload, bump] = useState(0);
  const [dialog, popup] = useState<Form>(),
    [toast, notify] = useState("");
  const refresh = () => bump((v) => v + 1);
  function expired() {
    setMe(undefined);
    popup(undefined);
    setStatus("login");
  }
  useEffect(() => {
    const abort = new AbortController();
    identity(abort.signal)
      .then((value) => {
        if (!abort.signal.aborted) {
          setMe(value);
          setStatus("ready");
        }
      })
      .catch((e) => {
        if (!abort.signal.aborted) {
          if (e instanceof ApiError && e.status === 401) expired();
          else setStatus("failed");
        }
      });
    return () => abort.abort();
  }, [reload]);
  useEffect(() => {
    if (status !== "ready") return;
    const route = () => {
      show(path());
      toggle(false);
      popup(undefined);
    };
    const visible = () => {
      if (document.visibilityState === "visible") refresh();
    };
    const back = (e: PageTransitionEvent) => {
      if (e.persisted) location.reload();
    };
    window.addEventListener("popstate", route);
    window.addEventListener("pageshow", back);
    document.addEventListener("visibilitychange", visible);
    const t = setInterval(() => {
      if (!document.hidden) refresh();
    }, 120000);
    return () => {
      window.removeEventListener("popstate", route);
      window.removeEventListener("pageshow", back);
      document.removeEventListener("visibilitychange", visible);
      clearInterval(t);
    };
  }, [status]);
  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("business-scheme", theme);
  }, [theme]);
  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => notify(""), 4200);
    return () => clearTimeout(t);
  }, [toast]);
  useEffect(() => {
    const paid = new URLSearchParams(location.search).get("paid");
    if (!me || !paid || !/^[a-f0-9]{32}$/.test(paid)) return;
    history.replaceState(null, "", location.pathname);
    api("business/sync/" + paid, "POST", {})
      .then(() => {
        refresh();
        notify("已同步支付结果");
      })
      .catch((e) => notify(e.message));
  }, [me?.id]);
  function go(p: string) {
    history.pushState(null, "", next(p));
    show(path());
    window.scrollTo(0, 0);
    toggle(false);
    popup(undefined);
  }
  const full = !admin || me?.role === "root";
  const menus: Group[] = me?.profile.subscription
    ? all
    : all
        .map(
          ([key, items]): Group => [
            key,
            items.filter((i) => !managed.includes(i[0])),
          ],
        )
        .filter((g) => g[1].length);
  const groups: Group[] = full
    ? menus
    : [
        [
          "管理",
          [
            ...adminNav
              .flatMap((g) => g[1])
              .filter((i) =>
                ["users", "groups", "tickets", "online"].includes(i[0]),
              ),
          ],
        ],
      ];
  const page = full ? tab : tab || "users";
  const section = groups.find((g) => g[1].some((i) => i[0] === page));
  const current = section?.[1].find((i) => i[0] === page);
  const title = current?.[1] || "管理后台";
  useEffect(() => {
    document.title = title + " · Atermius";
  }, [title]);
  if (status === "loading")
    return (
      <div className="loading">
        <RefreshCw className="spin" size={17} />
        正在验证账户
      </div>
    );
  if (!me || status === "failed" || (admin && !me.role))
    return (
      <Gate
        denied={!!me && admin && !me.role}
        admin={admin}
        failed={status === "failed"}
      />
    );
  const account = me.name;
  function done(result: Row) {
    popup(undefined);
    refresh();
    if (result.code || result.url) {
      popup({
        title: result.code ? "请保存凭证" : "推广链接已创建",
        message: result.code
          ? "完整内容仅在这里显示一次。请立即复制并妥善保管。"
          : "通过此链接访问后，在同一浏览器内注册时会记录来源。",
        extra: <Secret value={result.code || location.origin + result.url} />,
      });
    } else if (result.id && "amount" in result) {
      noticeOrder(result);
    } else {
      notify("操作已完成");
    }
  }
  function noticeOrder(result: Row) {
    if (result.amount === 0) {
      notify("权益已开通");
      return;
    }
    popup({
      title: "订单已创建",
      message:
        "应付金额 " + money(result.amount) + "，请在订单中选择支付方式。",
      extra: (
        <a className="primary" href={next("orders")}>
          查看订单 <ChevronRight size={15} />
        </a>
      ),
    });
  }
  return (
    <div className="shell">
      {mobile && (
        <button
          aria-label="关闭菜单"
          className="shade"
          onClick={() => toggle(false)}
        />
      )}
      <aside className={mobile ? "open" : ""}>
        <div className="side-head">
          <Brand />
          <button
            className="icon small-only"
            onClick={() => toggle(false)}
            aria-label="关闭导航"
          >
            <X size={18} />
          </button>
        </div>
        <nav>
          {groups.map(([label, items]) => (
            <div key={label} className="group">
              <div className="eyebrow">{label}</div>
              {items.map(([key, name, Icon]) =>
                key.startsWith("@") ? (
                  <a href={"/" + key.slice(1)} key={key}>
                    <Icon />
                    {name}
                    <ArrowUpRight className="end" />
                  </a>
                ) : (
                  <a
                    href={next(key)}
                    key={key}
                    aria-current={page === key ? "page" : undefined}
                    onClick={(ev) => {
                      if (ev.metaKey || ev.ctrlKey || ev.shiftKey) return;
                      ev.preventDefault();
                      go(key);
                    }}
                  >
                    <Icon />
                    {name}
                  </a>
                ),
              )}
            </div>
          ))}
          {admin && (
            <div className="group">
              <div className="eyebrow">实例与安全</div>
              <a href="/admin/instance">
                <Shield />
                实例控制台
                <ArrowUpRight className="end" />
              </a>
              <a href="/hosts">
                <LayoutGrid />
                终端工作区
                <ArrowUpRight className="end" />
              </a>
            </div>
          )}
        </nav>
        <div className="side-foot">
          {me.role && (
            <a className="switch" href={admin ? "/user" : "/admin"}>
              <ArrowRightLeft size={15} />
              {admin ? "切换至用户中心" : "切换至管理后台"}
            </a>
          )}
          <div className="avatar-line">
            <div className="avatar">{account[0]?.toUpperCase()}</div>
            <div>
              <b>{account}</b>
              <small>
                {(
                  {
                    root: "超级管理员",
                    admin: "管理员",
                    auditor: "审计员",
                  } as Row
                )[me.role || ""] || "个人账户"}
              </small>
            </div>
            <button
              className="icon"
              aria-label="退出当前中心"
              title="退出当前中心"
              onClick={() =>
                popup({
                  title: "退出当前中心",
                  message: "结束用户中心及管理后台会话。工作区登录保持不变。",
                  run: async () => {
                    await api("business/session", "DELETE");
                    expired();
                  },
                })
              }
            >
              <LogOut size={16} />
            </button>
          </div>
        </div>
      </aside>
      <main>
        <div className="bar">
          <button
            className="icon small-only"
            onClick={() => toggle(true)}
            aria-label="打开导航"
          >
            <Menu />
          </button>
          <span>{admin ? "管理后台" : "用户中心"}</span>
          <ChevronRight size={14} />
          <b>{title}</b>
          <div className="spacer" />
          <button
            className="icon"
            aria-label="刷新"
            title="刷新"
            onClick={refresh}
          >
            <RefreshCw size={17} />
          </button>
          <button
            className="icon"
            aria-label="切换主题"
            title="切换主题"
            onClick={() => tint(theme === "light" ? "dark" : "light")}
          >
            {theme === "light" ? <Moon size={18} /> : <Sun size={18} />}
          </button>
        </div>
        <div className="content">
          <div className="heading">
            <h1>{title}</h1>
            <span className="host">{location.hostname}</span>
          </div>
          {current ? (
            <Page
              key={page}
              admin={admin}
              me={me}
              page={page}
              go={go}
              open={popup}
              notice={notify}
              expired={expired}
              refresh={refresh}
              reload={reload}
            />
          ) : (
            <section className="card">
              当前身份不能打开此页面。{" "}
              <a className="link" href={prefix}>
                返回首页
              </a>
            </section>
          )}
        </div>
      </main>
      {toast && (
        <div role="status" className="toast">
          <CircleCheck size={17} />
          {toast}
        </div>
      )}
      {dialog && (
        <Modal
          key={dialog.title}
          form={dialog}
          onClose={() => popup(undefined)}
          done={done}
        />
      )}
    </div>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
