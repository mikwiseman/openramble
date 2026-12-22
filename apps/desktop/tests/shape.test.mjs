import assert from "node:assert/strict";
import { test } from "node:test";
import { shapedLines } from "../ui/shape.mjs";

test("marks become kinds and leave the words", () => {
  assert.deepEqual(shapedLines("# Launch\n\n- The build is ready\n\n- [ ] Send the notes"), [
    { kind: "title", words: "Launch" },
    { kind: "point", words: "The build is ready" },
    { kind: "task", words: "Send the notes" },
  ]);
});

test("a dash or a number sign inside a line is only a sign", () => {
  assert.deepEqual(shapedLines("Hi,\n\nTicket # 4 - it is open"), [
    { kind: "text", words: "Hi," },
    { kind: "text", words: "Ticket # 4 - it is open" },
  ]);
});
