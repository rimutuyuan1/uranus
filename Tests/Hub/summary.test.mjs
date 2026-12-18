import test from "node:test";
import assert from "node:assert/strict";
import { summaryService } from "../../Sources/Uranus/SessionHub/summary.mjs";
const id = "00000000-0000-4000-8000-000000000001",
  child = "00000000-0000-4000-8000-000000000002",
  other = "00000000-0000-4000-8000-000000000003";
const action = { id, ids: [child], revision: 3, language: "zh" };
const eligible =
  (patch = {}) =>
  async () => ({
    revision: 3,
    rows: [
      {
        id,
        hub: true,
        children: [
          { id: child, parent: id, title: "untrusted input", children: [] },
          { id: other, parent: id, agent: true, children: [] },
        ],
        ...patch,
      },
    ],
  });
test("only a verified Hub and selected direct chats can be summarized", async () => {
  const run = summaryService();
  const rpc = () => assert.fail("No RPC allowed");
  for (const patch of [{ hub: false }, { agent: true }, { children: [] }]) {
    await assert.rejects(
      run(rpc, eligible(patch), "summarize", action),
      /stale/,
    );
  }
  for (const patch of [
    { ids: [other] },
    { ids: [id] },
    { ids: [child, child] },
    { ids: [] },
    { id: "bad" },
    { revision: 0 },
  ]) {
    await assert.rejects(
      run(rpc, eligible(), "summarize", { ...action, ...patch }),
      /invalid|stale/,
    );
  }
});
test("send one fixed summary and match receipt to the actual turn", async () => {
  const run = summaryService();
  let sent,
    queued = true,
    matching = false,
    status = "interrupted",
    phase = "commentary";
  const rpc = async (method, p) => {
    assert.equal(p.threadId, id);
    if (method === "thread/queue/list")
      return { data: sent && queued ? [sent] : [] };
    if (method === "thread/queue/add") {
      assert.ok(!sent);
      sent = p;
      return {
        queuedSubmission: {
          id: "submission",
          clientUserMessageId: p.clientUserMessageId,
        },
      };
    }
    if (method === "thread/turns/list")
      return { data: [{ id: "turn", status }] };
    assert.equal(method, "thread/items/list");
    return {
      data: [
        {
          item:
            p.sortDirection === "asc"
              ? {
                  type: "userMessage",
                  clientId: matching ? sent.clientUserMessageId : "old",
                }
              : { type: "agentMessage", phase },
        },
      ],
    };
  };
  const probe = async () =>
    (await run(rpc, eligible(), "summaryStatus", { id })).state;
  assert.equal(await probe(), "unknown");
  const result = await run(rpc, eligible(), "summarize", {
    ...action,
    text: "arbitrary command",
  });
  assert.equal(result.state, "queued");
  assert.ok(sent.input[0].text.includes(child));
  assert.ok(!sent.input[0].text.includes(other));
  assert.doesNotMatch(sent.input[0].text, /untrusted input|arbitrary command/);
  await assert.rejects(run(rpc, eligible(), "summarize", action), /duplicate/);
  assert.equal(await probe(), "queued");
  queued = false;
  assert.equal(await probe(), "unknown");
  matching = true;
  assert.equal(await probe(), "received");
  status = "completed";
  assert.equal(await probe(), "ended");
  phase = "final_answer";
  assert.equal(await probe(), "replied");
});
test("no dispatch with pending work, unsupported queue, or uncertain prior receipt", async () => {
  const run = summaryService();
  await assert.rejects(
    run(async () => ({ data: [{}] }), eligible(), "summarize", action),
    /queued/,
  );
  await assert.rejects(
    run(
      async () => {
        throw Error("offline");
      },
      eligible(),
      "summarize",
      action,
    ),
    /unsupported/,
  );
  await assert.rejects(
    run(async () => ({ data: [] }), eligible(), "summarize", action),
    /unconfirmed/,
  );
  await assert.rejects(
    run(async () => assert.fail(), eligible(), "summarize", action),
    /duplicate/,
  );
});
