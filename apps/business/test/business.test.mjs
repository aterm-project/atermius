import test from "node:test";
import assert from "node:assert/strict";
import {
  fixed,
  sheetCell,
  currency,
  exportHeading,
  afterDiscount,
} from "../src/amount.mjs";
test("USD cents and basis point parsing", () => {
  for (const [value, expected] of [
    ["0.29", 29],
    ["1.1", 110],
    ["12.50", 1250],
    ["0", 0],
    ["100", 10000],
  ])
    assert.equal(fixed(value), expected);
  for (const value of [
    "-1",
    "1e2",
    "1.001",
    "NaN",
    "",
    "0x20",
    "100000000000000000000",
  ])
    assert.throws(() => fixed(value));
  assert.equal(fixed("-3.51", true), -351);
});
test("CSV exports neutralize formulas and escape quotes", () => {
  assert.equal(sheetCell(" =1"), '"\' =1"');
  assert.equal(sheetCell('a"b'), '"a""b"');
});

test("all commercial amounts and CSV headers are explicit USD", () => {
  assert.equal(currency(300), "USD 3.00");
  assert.equal(currency(29), "USD 0.29");
  assert.equal(currency(-123456), "-USD 1,234.56");
  for (const field of [
    "balance",
    "earnings",
    "amount",
    "refunds",
    "revenue",
    "price",
    "value",
    "recharge",
  ])
    assert.equal(exportHeading(field, "金额"), "金额 (USD)");
  assert.equal(exportHeading("days", "天数"), "天数");
  assert.equal(afterDiscount(9000, 1250), 7875);
  assert.equal(afterDiscount(999, 500), 950);
});
