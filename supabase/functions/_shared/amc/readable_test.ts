import { assertEquals, assertRejects } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { readableJson } from "./readable.ts";

const answers = (...list: { json?: unknown; text: string }[]) => {
  let n = 0;
  return { call: () => Promise.resolve(list[n++]), used: () => n };
};

Deno.test("a readable answer is used at once", async () => {
  const a = answers({ json: { global_rating: 4 }, text: "" });
  assertEquals(await readableJson(a.call), { global_rating: 4 });
  assertEquals(a.used(), 1);
});

Deno.test("an unreadable answer is asked for once more, and reported", async () => {
  const seen: number[] = [];
  const a = answers({ text: '{"global_rating": 4, "doma' }, { text: '{"global_rating": 3}' });
  assertEquals(await readableJson(a.call, (n) => seen.push(n)), { global_rating: 3 });
  assertEquals(seen, [1]);
});

Deno.test("two unreadable answers fail; a failed call is not repeated here", async () => {
  const a = answers({ text: "x" }, { text: "[1]" }, { text: "{}" });
  await assertRejects(() => readableJson(a.call), Error, "unreadable twice");
  assertEquals(a.used(), 2);
  let calls = 0;
  await assertRejects(() => readableJson(() => { calls++; return Promise.reject(new Error("429")); }), Error, "429");
  assertEquals(calls, 1);
});
