import test from "node:test";
import assert from "node:assert/strict";
import {
  mkdtempSync,
  rmSync,
  writeFileSync,
  mkdirSync,
  appendFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  activeTurn,
  localUnread,
  panelProgress,
  desktopHub,
  syncThread,
} from "../../Sources/Uranus/SessionHub/codex-tree.js";
const id = "00000000-0000-4000-8000-000000000001";
const pin = "01984de2-8f74-7c91-a3b2-5c5e937cf318";
function fixture() {
  const item = { id, section: null, archived: false };
  const writes = [];
  async function request(method, p) {
    if (method === "thread/list") {
      assert.equal(p.currentAccountOnly, true);
      assert.equal(p.useStateDbOnly, true);
      if (p.includedThreadIds) assert.deepEqual(p.includedThreadIds, [id]);
      else assert.equal(p.sectionId, pin);
      return {
        data:
          p.archived === item.archived &&
          (!p.sectionId || item.section?.id === p.sectionId)
            ? [item]
            : [],
      };
    }
    assert.equal(p.threadId, id);
    writes.push(method);
    if (method === "thread/section/move")
      item.section = p.sectionId ? { id: p.sectionId } : null;
    else if (method === "thread/archive") item.archived = true;
    else if (method === "thread/unarchive") item.archived = false;
    else assert.fail(method);
    return {};
  }
  const view = desktopHub(async (action) => {
    assert.equal(action, undefined);
    return {
      rows: item.archived ? [] : [{ id, children: [] }],
      pins: ["ignored-local-pin"],
    };
  }, request);
  return { item, writes, request, view };
}
test("desktop pin state overrides local shortcuts and follows both directions", async () => {
  const { view, item, writes } = fixture();
  assert.deepEqual((await view()).pins, []);
  item.section = { id: pin };
  assert.deepEqual((await view()).pins, [id]);
  await view({ op: "pin", id, pinned: true });
  assert.equal(writes.length, 0);
  assert.deepEqual((await view({ op: "pin", id, pinned: false })).pins, []);
  assert.equal(item.section, null);
  assert.deepEqual((await view({ op: "pin", id, pinned: true })).pins, [id]);
  assert.equal(item.section.id, pin);
});
test("archive and restore round trip preserves native pin", async () => {
  const { view, item, writes } = fixture();
  item.section = { id: pin };
  const archived = await view({ op: "archive", confirmed: true, id });
  assert.deepEqual(archived.rows, []);
  assert.deepEqual(archived.pins, []);
  const restored = await view({ op: "restore", confirmed: true, id });
  assert.deepEqual(restored.pins, [id]);
  assert.deepEqual(writes, ["thread/archive", "thread/unarchive"]);
});
test("refuse stale targets, custom section moves and unconfirmed archive", async () => {
  const { view, item, writes } = fixture();
  await assert.rejects(view({ op: "restore", id, confirmed: true }), /stale/);
  await assert.rejects(view({ op: "archive", id }), /invalid/);
  item.section = { id: "custom" };
  await assert.rejects(view({ op: "pin", id, pinned: true }), /custom-section/);
  assert.equal(writes.length, 0);
});
test("never report success for a lock conflict or an unverified write", async () => {
  const { request } = fixture();
  const locked = async (m, p) => {
    if (m === "thread/archive") throw Error("already has an active writer");
    return request(m, p);
  };
  await assert.rejects(
    syncThread(locked, { op: "archive", id, confirmed: true }),
    /busy/,
  );
  const ignored = async (m, p) => (m === "thread/list" ? request(m, p) : {});
  await assert.rejects(
    syncThread(ignored, { op: "archive", id, confirmed: true }),
    /not-verified/,
  );
  await assert.rejects(
    syncThread(ignored, { op: "pin", id, pinned: true }),
    /not-verified/,
  );
});

function temp(t) {
  const dir = mkdtempSync(join(tmpdir(), "hub-progress-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}
test("only a matching current task event can confirm an interrupted turn", async (t) => {
  const home = temp(t);
  mkdirSync(join(home, "sessions"));
  const path = join(home, "sessions", "rollout-" + id + ".jsonl");
  const thread = { id, path };
  const event = (type) =>
    JSON.stringify({
      timestamp: "2026-12-15",
      ordinal: 21,
      type: "event_msg",
      payload: { type, turn_id: "turn1" },
    }) + "\n";
  writeFileSync(
    path,
    event("task_started") +
      JSON.stringify({ type: "message", text: event("task_complete") }) +
      "\n",
  );
  assert.equal(await activeTurn(thread, "turn1", home), true);
  assert.equal(await activeTurn(thread, "other", home), false);
  assert.equal(
    await activeTurn(thread, "turn1", join(home, "elsewhere")),
    false,
  );
  appendFileSync(path, event("task_complete"));
  assert.equal(await activeTurn(thread, "turn1", home), false);
});
test("board changes use only direct members and distinguish a new reply from a new turn", (t) => {
  const dir = temp(t);
  const file = join(dir, id + ".json");
  const childId = "00000000-0000-4000-8000-000000000002";
  const task = {
    state: "完成",
    key: "topic",
    owner: childId,
    turn: "t1",
    summary: "sensitive",
    evidence: "private path",
  };
  const get = (changes = {}, parent = {}, unread = new Set([childId])) => {
    const child = {
      id: childId,
      parent: id,
      creator: id,
      turn: "t1",
      status: "completed",
      children: [],
      ...changes,
    };
    const hub = { id, hub: true, children: [child], ...parent };
    panelProgress([hub], dir, unread);
    return { hub, child };
  };
  writeFileSync(file, JSON.stringify([task]));
  const { hub, child } = get();
  assert.equal(child.progress.state, "done");
  assert.doesNotMatch(JSON.stringify(hub), /sensitive|private path/);
  assert.equal(get({ status: "unknown" }).child.progress.state, "done");
  const unsynced = get({ turn: "t2", status: "unknown" });
  assert.equal(unsynced.child.progress.state, "unavailable");
  assert.equal(unsynced.child.progress.tasks[0].state, "done");
  assert.equal(unsynced.hub.progress.state, "unavailable");
  assert.equal(
    get({ turn: null, status: "unknown" }).child.progress.state,
    "unavailable",
  );
  const activeHub = get({ turn: "t2" }, { status: "inProgress" });
  assert.equal(activeHub.hub.progress.state, "running");
  assert.equal(activeHub.hub.progress.nested[0].state, "updated");
  assert.equal(
    get({ turn: "t2", status: "inProgress" }).child.progress.state,
    "running",
  );
  const newer = { turn: "t2" };
  assert.equal(get(newer).child.progress.state, "updated");
  const desktop = (ids) =>
    localUnread({
      version: 1,
      unreadByIdentity: {
        user: { "local:home": ids, "durable:remote": [childId] },
      },
      legacyMigration: { unreadThreadIdsByHostId: { local: [childId] } },
    });
  const unread = get(newer, {}, desktop([childId]));
  assert.equal(unread.hub.progress.state, "updated");
  assert.equal(unread.hub.progress.inherited, true);
  const seen = get(newer, {}, desktop([]));
  assert.equal(seen.child.progress.state, "done");
  assert.equal(seen.hub.progress, undefined);
  assert.equal(
    get(newer, { rootTurn: "t2", callback: childId }, desktop([])).child
      .progress.state,
    "done",
  );
  const live = get({ turn: "t3", status: "inProgress" }, {}, desktop([]));
  assert.equal(live.child.progress.state, "running");
  assert.equal(live.child.progress.inherited, false);
  assert.equal(live.hub.progress.inherited, true);
  assert.equal(
    get({ turn: "t4" }, {}, desktop([childId])).child.progress.state,
    "updated",
  );
  assert.equal(get(newer, {}, localUnread(null)).hub.progress, undefined);
  writeFileSync(file, JSON.stringify([{ ...task, state: "进行中" }]));
  assert.equal(get(newer, {}, desktop([])).child.progress.state, "assigned");
  writeFileSync(file, JSON.stringify([task]));
  const reply = get({ turn: "t2" }, { rootTurn: "t2", callback: childId });
  assert.equal(reply.child.progress.state, "report");
  assert.deepEqual(reply.hub.progress.nested, [
    { id: childId, state: "report" },
  ]);
  assert.equal(
    get({ turn: "t2", creator: null }, { rootTurn: "t2", callback: childId })
      .child.progress.state,
    "updated",
  );
  writeFileSync(
    file,
    JSON.stringify([task, { ...task, key: "next", turn: "t2" }]),
  );
  assert.equal(get({ turn: "t2" }).child.progress.state, "done");
  writeFileSync(
    file,
    JSON.stringify([task, { ...task, key: "other", state: "待决策" }]),
  );
  assert.equal(get().hub.progress.state, "decision");
  assert.equal(get({}, { children: [] }).hub.progress, undefined);
  assert.equal(get({}, { hub: false }).child.progress, undefined);
  writeFileSync(file, JSON.stringify([{ ...task, state: "待核验" }]));
  assert.equal(get().child.progress.state, "review");
  assert.equal(get().hub.progress.state, "review");
  writeFileSync(file, "{");
  assert.equal(get().hub.boardUnavailable, true);
  assert.equal(get().hub.progress.state, "unavailable");
});

test("long active turns survive chunk boundaries, incremental polling, aborts and log replacement", async (t) => {
  const home = temp(t);
  mkdirSync(join(home, "sessions"));
  const path = join(home, "sessions", "rollout-" + id + ".jsonl");
  const thread = { id, path };
  const event = (type, turn = "t1") =>
    JSON.stringify({
      timestamp: "2026-12-15T10:00:00Z",
      ordinal: 7,
      type: "event_msg",
      payload: { type, turn_id: turn },
    }) + "\n";
  const start = event("task_started");
  const chunkSize = 128 * 1024;
  const cursor = {};
  // Place the most recent task_started header across a chunk boundary.
  writeFileSync(
    path,
    event("task_complete", "old") +
      start +
      "x".repeat(41 * chunkSize + 37 - start.length - 1) +
      "\n",
  );
  assert.equal(await activeTurn(thread, "t1", home, cursor), true);
  assert.ok(cursor.size > 4 * 1024 * 1024);
  assert.equal(await activeTurn(thread, "t1", home, cursor), true);
  appendFileSync(
    path,
    JSON.stringify({ type: "message", text: event("turn_aborted") }) + "\n",
  );
  assert.equal(await activeTurn(thread, "t1", home, cursor), true);
  const stop = event("turn_aborted");
  appendFileSync(path, stop.slice(0, 36));
  await activeTurn(thread, "t1", home, cursor);
  appendFileSync(path, stop.slice(36));
  assert.equal(await activeTurn(thread, "t1", home, cursor), false);
  appendFileSync(path, event("task_started", "t2"));
  assert.equal(await activeTurn(thread, "t2", home, cursor), true);
  assert.equal(await activeTurn(thread, "t1", home, cursor), false);
  assert.equal(await activeTurn(thread, "t2", home, cursor), true);
  writeFileSync(path, event("task_complete", "t2"));
  assert.equal(await activeTurn(thread, "t2", home, cursor), false);
});
