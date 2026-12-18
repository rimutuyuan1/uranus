import { test } from "node:test";
import assert from "node:assert/strict";
import {
  forest,
  options,
  outline,
  snapshot,
  source,
} from "../../Sources/Uranus/SessionHub/codex-tree.js";

const id = (n) => "00000000-0000-4000-8000-" + String(n).padStart(12, "0");
const [root, hub, worker] = [1, 2, 3].map(id);
const item = (parent, name = "create_thread") => ({
  type: "functionCallOutput",
  namespace: "codex_app",
  name,
  output:
    "<codex_delegation>\n  <source_thread_id>" +
    parent +
    "</source_thread_id>\n  <input>private text</input>\n</codex_delegation>",
});

test("recognize the two host namespaces without interpreting arbitrary content", () => {
  const original = item(root);
  assert.equal(source(original, "create_thread"), root);
  assert.equal(
    source({ ...original, namespace: "codex_tui" }, "create_thread"),
    root,
  );
  for (const override of [
    { type: "userMessage" },
    { namespace: "other" },
    { name: "send_message_to_thread" },
    { output: "garbage" },
    item("not-an-id"),
  ])
    assert.equal(source({ ...original, ...override }, "create_thread"), null);
});

test("preserve members when parents are missing or cyclic", () => {
  const rows = forest([
    { id: root, parent: hub },
    { id: hub, parent: root },
    { id: worker, parent: id(4), callback: id(5) },
  ]);
  assert.deepEqual(
    rows.map((r) => r.id),
    [root, hub, worker],
  );
  assert.ok(rows.every((r) => !r.parent && !r.callback));
  assert.equal(forest([{ id: root, parent: root }]).length, 1);
});

test("independent child replies never reverse the tree, even across pages and directories", async () => {
  const thread = (id, name, cwd) => ({ id, name, cwd, updatedAt: 10 });
  const args = options(["--cwd", "/one", "--cwd", "/two"]);
  const cache = new Map();
  let reads = 0;
  async function rpc(method, p) {
    if (method === "thread/list") {
      assert.equal(p.currentAccountOnly, true);
      return p.cursor
        ? { data: [thread(root, "Root", "/one"), thread(hub, "Hub", "/two")] }
        : {
            data: [
              thread(worker, "Worker", "/two"),
              thread(id(4), "other", "/other"),
            ],
            nextCursor: "2",
          };
    }
    assert.notEqual(p.threadId, id(4));
    reads++;
    if (method === "thread/turns/list")
      return {
        data: [{ id: p.threadId, rootTurnId: worker, status: "completed" }],
      };
    assert.equal(method, "thread/items/list");
    assert.equal(p.limit, 1);
    const first =
      p.threadId === hub
        ? item(root)
        : p.threadId === worker
          ? item(hub)
          : null;
    return {
      data: [
        {
          item:
            p.turnId && p.threadId === hub
              ? item(worker, "send_message_to_thread")
              : first,
        },
      ],
    };
  }
  const rows = await snapshot(rpc, args, cache);
  const child = rows[0].children[0];
  assert.equal(child.id, hub);
  assert.equal(child.callback, worker);
  assert.equal(child.rootTurn, child.children[0].turn);
  assert.equal(child.children[0].id, worker);
  assert.ok(!JSON.stringify(rows).includes("private text"));
  assert.match(outline(rows), /Root.*\n  └─ Hub.*\n     └─ Worker/);
  const before = reads;
  assert.deepEqual(await snapshot(rpc, args, cache), rows);
  assert.equal(reads, before);
});

test("forked history is not a fresh delegation", async () => {
  const rows = await snapshot(
    async (method, p) => {
      if (method === "thread/list")
        return {
          data: [
            { id: root, cwd: "/x" },
            { id: hub, cwd: "/x", forkedFromId: worker },
          ],
        };
      if (method === "thread/turns/list")
        return { data: [{ id: worker, status: "interrupted" }] };
      return { data: [{ item: item(root) }] };
    },
    options(["--id", root, "--id", hub]),
  );
  assert.equal(rows.length, 2);
  assert.equal(rows[1].status, "unknown");
  assert.equal(rows[1].parent, null);
});

test("reject ambiguous scope and missing or malformed IDs", async () => {
  for (const args of [
    ["--id", "invalid"],
    ["--id", worker, "--cwd", "."],
    ["--json", "--live"],
  ])
    assert.throws(() => options(args));
  await assert.rejects(
    snapshot(async () => ({ data: [] }), options(["--id", root])),
    /unavailable/,
  );
});

test("all-local follows account pagination without limiting results to seed chats", async () => {
  const scope = options(["--id", root, "--all-local", "--live"]);
  const cache = new Map();
  const rpc = async (method, p) => {
    if (method === "thread/list") {
      assert.equal(p.currentAccountOnly, true);
      assert.equal(p.archived, false);
      assert.equal(p.includedThreadIds, undefined);
      const entry = (id) => ({ id, cwd: "/local", name: "A", updatedAt: 1 });
      return p.cursor
        ? { data: [entry(worker)] }
        : { data: [entry(root), entry(hub)], nextCursor: "page2" };
    }
    if (method === "thread/turns/list")
      return {
        data: [{ id: p.threadId, rootTurnId: p.threadId, status: "completed" }],
      };
    return { data: [{ item: p.threadId === worker ? item(hub) : null }] };
  };
  assert.equal((await snapshot(rpc, scope, cache)).length, 3);
  const rows = await snapshot(rpc, scope, cache);
  assert.equal(rows.length, 2);
  assert.equal(rows[1].children[0].id, worker);
});

test("archive index remains separate, paginates and never reads conversation items", async () => {
  const { archivedIndex } = await import("../../Sources/Uranus/SessionHub/codex-tree.js");
  const entries = await archivedIndex(async (method, p) => {
    assert.equal(method, "thread/list");
    assert.equal(p.archived, true);
    assert.equal(p.currentAccountOnly, true);
    return {
      data: [
        {
          id: p.cursor ? worker : root,
          cwd: "/dir",
          name: "old",
          updatedAt: 42,
          preview: "not for display",
        },
      ],
      nextCursor: p.cursor ? null : "2",
    };
  });
  assert.deepEqual(
    entries.map((x) => x.id),
    [root, worker],
  );
  assert.ok(entries.every((x) => x.archived && !("preview" in x)));
});

test("live native agents attach across pages and never become independent roots", async () => {
  const scope = options(["--all-local", "--live"]);
  const agent = (key, parent) => ({
    id: key,
    cwd: "/abc",
    updatedAt: 1,
    source: {
      subAgent: {
        thread_spawn: {
          parent_thread_id: parent,
          agent_nickname: "agent " + key.slice(-1),
        },
      },
    },
  });
  const rpc = async (method, p) => {
    if (method === "thread/list") {
      if (!p.sourceKinds)
        return {
          data: [{ id: root, cwd: "/abc", name: "Root", updatedAt: 1 }],
        };
      assert.deepEqual(p.sourceKinds, ["subAgentThreadSpawn"]);
      assert.equal(p.archived, false);
      assert.equal(p.currentAccountOnly, true);
      return p.cursor
        ? { data: [agent(hub, root), agent(id(5), id(6)), agent(id(6), id(5))] }
        : {
            data: [
              agent(worker, hub),
              agent(id(4), id(7)),
              { ...agent(id(8), root), ephemeral: true },
            ],
            nextCursor: "next",
          };
    }
    if (method === "thread/turns/list")
      return {
        data:
          p.threadId === hub ? [] : [{ id: p.threadId, status: "completed" }],
      };
    assert.equal(p.threadId, root);
    return { data: [] };
  };
  const rows = await snapshot(rpc, scope);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].children.length, 1);
  const child = rows[0].children[0];
  assert.equal(child.agent, true);
  assert.equal(child.status, "empty");
  assert.equal(child.children[0].id, worker);
  assert.equal(child.children[0].title, "agent 3");
  assert.equal(child.children[0].parent, hub);
  const fallback = await snapshot((method, p) => {
    if (p.sourceKinds) throw Error("offline");
    return rpc(method, p);
  }, scope);
  assert.equal(fallback[0].children.length, 0);
});
