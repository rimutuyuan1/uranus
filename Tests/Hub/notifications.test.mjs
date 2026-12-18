import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createHub } from "../../Sources/Uranus/SessionHub/session-hub.js";
import { forest, options } from "../../Sources/Uranus/SessionHub/codex-tree.js";
import { hubNotifications } from "../../Sources/Uranus/SessionHub/notifications.mjs";

const [id, a, b, c, native, sub] = [1, 2, 3, 4, 5, 6].map(
  (i) => "00000000-0000-4000-8000-00000000000" + i,
);
function setup(t) {
  const dir = mkdtempSync(join(tmpdir(), "uranus-init-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const base = forest([
    { id, title: "untrusted title" },
    { id: a },
    { id: b },
    { id: c },
    { id: sub, parent: a },
    { id: native, parent: id, agent: true },
  ]);
  const layout = createHub(
    options(["--all-local"]),
    async () => base,
    forest,
    dir,
  );
  const log = {
    sent: [],
    wakes: [],
    jobs: [],
    reply: "Hub 已就绪。",
    skill: true,
  };
  const request = async (method, p) => {
    assert.equal(p.threadId, id);
    switch (method) {
      case "thread/queue/list":
        return { data: log.busy ? [{}] : [] };
      case "thread/queue/add":
        log.sent.push(p);
        if (log.connectionLost) throw Error("closed");
        return {
          queuedSubmission: {
            id: "receipt",
            clientUserMessageId: p.clientUserMessageId,
          },
        };
      case "thread/turns/list":
        return { data: [{ id: "turn", status: log.turn || "completed" }] };
      case "thread/items/list":
        return {
          data: [
            {
              item:
                p.sortDirection === "asc"
                  ? {
                      type: "userMessage",
                      clientId: log.sent.at(-1).clientUserMessageId,
                    }
                  : {
                      type: "agentMessage",
                      phase: "final_answer",
                      text: log.reply,
                    },
            },
          ],
        };
      default:
        assert.fail(method);
    }
  };
  const make = () =>
    hubNotifications({
      dir,
      readTree: () => layout(),
      request,
      wake: async (target) => {
        log.wakes.push(target);
        if (log.wakeFailed) throw Error();
      },
      hasSkill: async () => log.skill,
      schedule: (job, ms) => log.jobs.push({ job, ms }),
    });
  const service = make();
  async function change(action) {
    const before = await layout();
    const after = await layout({ ...action, revision: before.revision });
    service.change({ ...action, language: "zh" }, before, after);
  }
  const flush = async () => {
    for (const { job } of log.jobs.splice(0)) await job();
  };
  return { dir, log, layout, make, service, change, flush };
}
const init = { op: "setHub", id, enabled: true };
test("new empty Hub initializes once, survives reopening and needs an explicit acknowledgement", async (t) => {
  const { log, change, flush, service, make, dir } = setup(t);
  await change(init);
  await change(init);
  assert.equal((await service.status(id)).state, "merging");
  await flush();
  assert.deepEqual(log.wakes, [id]);
  assert.equal(log.sent.length, 1);
  assert.doesNotMatch(log.sent[0].input[0].text, /untrusted title/);
  assert.ok(!log.sent[0].input[0].text.includes(native));
  log.turn = "inProgress";
  assert.equal((await service.status(id)).state, "received");
  log.turn = "completed";
  assert.equal((await make().status(id)).state, "replied");
  assert.doesNotMatch(
    readFileSync(join(dir, id + ".json"), "utf8"),
    /untrusted title|Hub 已就绪/,
  );
  log.reply = "Something unrelated";
  await service.reinitialize(id, "zh");
  await service.reinitialize(id, "zh");
  await flush();
  assert.equal(log.sent.length, 2);
  assert.equal((await service.status(id)).state, "unverified");
});
test("creation + picker + two additions merge, removed children and grandchildren are omitted", async (t) => {
  const { log, change, flush, service } = setup(t);
  await change(init);
  service.hold(id, true);
  await log.jobs[0].job();
  assert.equal(log.sent.length, 0);
  await change({ op: "addChildren", id, ids: [a, b] });
  service.hold(id, false);
  await change({ op: "bind", id: c, parent: id });
  await change({ op: "bind", id: b, parent: null });
  await flush();
  assert.deepEqual(log.wakes, [id]);
  assert.equal(log.sent.length, 1);
  const text = log.sent[0].input[0].text;
  assert.ok(text.startsWith("$hub ") && text.includes(a) && text.includes(c));
  assert.match(text, /明确同意后再创建/);
  assert.equal(text.split(a).length, 2);
  for (const other of [b, sub, native]) assert.ok(!text.includes(other));
  assert.equal((await service.status(id)).kind, "init");
});
test("existing Hub receives one batch, no duplicate on a no-op, explicit reinit uses current members", async (t) => {
  const { log, change, flush, layout, service } = setup(t);
  await layout({ ...init, revision: 0 });
  await change({ op: "addChildren", id, ids: [a, b, c] });
  await change({ op: "bind", id: c, parent: id });
  log.reply = "分工已同步";
  await flush();
  assert.equal(log.sent.length, 1);
  assert.equal((await service.status(id)).kind, "members");
  assert.equal((await service.status(id)).state, "replied");
  await change({ op: "bind", id: b, parent: null });
  log.skill = false;
  await service.reinitialize(id, "en");
  await flush();
  assert.equal(log.sent.length, 2);
  const text = log.sent.at(-1).input[0].text;
  assert.match(text, /explicit approval/);
  assert.ok(
    !text.includes("$hub") &&
      !text.includes(b) &&
      text.includes(a) &&
      text.includes(c),
  );
});
test("grouping-only, deactivation, and ordinary parents never wake threads", async (t) => {
  const { log, change, flush, service } = setup(t);
  await change({ ...init, groupOnly: true });
  await change({ op: "addChildren", id, ids: [a] });
  await change({ ...init, enabled: false });
  await change({ op: "addChildren", id, ids: [b] });
  await change(init);
  await change({ ...init, enabled: false });
  await flush();
  assert.equal(log.sent.length, 0);
  await assert.rejects(service.reinitialize(id, "zh"), /stale/);
});
test("queue collisions and uncertain writes preserve layout, never auto-repeat", async (t) => {
  const { log, change, flush, service, layout } = setup(t);
  log.busy = true;
  await change(init);
  await flush();
  assert.equal((await service.status(id)).state, "blocked");
  assert.equal(log.sent.length, 0);
  log.busy = false;
  log.connectionLost = true;
  await service.reinitialize(id, "zh");
  await flush();
  assert.equal((await service.status(id)).state, "unconfirmed");
  await service.reinitialize(id, "zh");
  await flush();
  assert.equal(log.sent.length, 1);
  assert.equal(log.wakes.length, 0);
  assert.ok((await layout()).rows.find((r) => r.id === id).hub);
});
test("closing the panel flushes pending setup once", async (t) => {
  const { log, change, flush, service } = setup(t);
  await change(init);
  service.hold(id, true);
  await service.flush();
  await flush();
  assert.equal(log.sent.length, 1);
});
