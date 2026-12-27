import test from "node:test";
import assert from "node:assert/strict";
import { fixed, sheetCell } from "../src/amount.mjs";
test("fen and basis point parsing", () => {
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
