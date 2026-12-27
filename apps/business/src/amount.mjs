// Convert user-entered decimals without a floating-point money calculation.
export function fixed(value, negative = false) {
  const raw = String(value).trim();
  if (!/^-?\d+(?:\.\d{1,2})?$/.test(raw) || (!negative && raw.startsWith("-")))
    throw Error("请填写最多两位小数的有效金额或比例");
  const [whole, frac = ""] = raw.replace("-", "").split(".");
  const result = Number(whole) * 100 + Number(frac.padEnd(2, "0"));
  if (!Number.isSafeInteger(result)) throw Error("数值超出范围");
  return raw.startsWith("-") ? -result : result;
}
export const CURRENCY = "USD";
const usd = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: CURRENCY,
  currencyDisplay: "code",
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});
export function currency(cents) {
  return usd.format(cents / 100).replaceAll("\u00a0", " ");
}
export function afterDiscount(cents, bps = 0) {
  return cents - Math.floor((cents * Number(bps || 0)) / 10000);
}
export const monetaryFields = new Set([
  "amount",
  "price",
  "value",
  "balance",
  "earnings",
  "refunds",
  "revenue",
  "recharge",
]);
export function exportHeading(key, title) {
  return monetaryFields.has(key) ? title + " (" + CURRENCY + ")" : title;
}
export function sheetCell(value) {
  const raw = String(value ?? "");
  return (
    '"' +
    (/^[\s]*[+@=\-]/.test(raw) ? "'" : "") +
    raw.replaceAll('"', '""') +
    '"'
  );
}
