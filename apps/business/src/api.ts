import { CURRENCY } from "./amount.mjs";
export type Row = Record<string, any>;
export interface Me {
  id: string;
  name: string;
  role: "root" | "admin" | "auditor" | null;
  profile: Row;
}
export class ApiError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}
let actor = "";
export async function api(
  path: string,
  method = "GET",
  body?: Row,
  signal?: AbortSignal,
): Promise<Row> {
  const res = await fetch("/api/v1/" + path, {
    method,
    credentials: "same-origin",
    cache: "no-store",
    signal,
    headers: {
      "X-Atermius-Business": "1",
      ...(actor ? { "X-Business-Account": actor } : {}),
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => null);
  if (!res.ok || !data) {
    const reason: Record<string, string> = {
      401: "请重新通过工作区登录",
      403: "当前账户没有此权限",
      404: "未找到记录，请刷新",
      409: "记录已变更，请刷新后重试",
      429: "操作频繁，请稍后重试",
    };
    throw new ApiError(
      res.status,
      data?.error?.message || reason[res.status] || "服务暂时不可用",
    );
  }
  return data;
}
export async function identity(signal?: AbortSignal): Promise<Me> {
  const data = await api("business/me", "GET", undefined, signal);
  if (actor && actor !== data.id)
    throw new ApiError(401, "账户已更换，请重新打开");
  if (data.profile?.settings?.currency !== CURRENCY)
    throw new ApiError(409, "账本币种不符，请刷新页面");
  actor = data.id;
  return data as Me;
}
export function view(
  page: string,
  admin: boolean,
  params: Record<string, string> = {},
  signal?: AbortSignal,
) {
  const qs = new URLSearchParams({ ...params, admin: String(admin) });
  return api("business/view/" + page + "?" + qs, "GET", undefined, signal);
}
export function act(action: string, params: Row, request: string) {
  return api("business/act", "POST", {
    ...params,
    action,
    request,
    currency: CURRENCY,
  });
}
