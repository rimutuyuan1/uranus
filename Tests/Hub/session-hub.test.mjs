import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, readFileSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createHub, flatten } from "../../Sources/Uranus/SessionHub/session-hub.js";
import { forest, options } from "../../Sources/Uranus/SessionHub/codex-tree.js";

const [root, hub, worker, other] = [1, 2, 3, 4].map(
  (n) => "00000000-0000-4000-8000-00000000000" + n,
);
const base = [
  { id: root, title: "private title" },
  { id: hub, parent: root, callback: worker },
  { id: worker, parent: hub },
];
function setup(t) {
  const dir = mkdtempSync(join(tmpdir(), "hub-layout-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const create = (scope = options(["--id", root])) =>
    createHub(
      scope,
      async (extra) =>
        forest([
          ...base,
          ...(extra.includes(other)
            ? [{ id: other, folder: "elsewhere" }]
            : []),
        ]),
      forest,
      dir,
    );
  return { run: create(), create, dir };
}
const find = (v, id) => flatten(v.rows).find((row) => row.id === id);
test("moving, detaching and restoring keep creator and message provenance", async (t) => {
  const { run, create, dir } = setup(t);
  const bind = await run({ op: "bind", id: worker, parent: root, revision: 0 });
  assert.equal(find(bind, worker).parent, root);
  assert.equal(find(bind, worker).creator, hub);
  assert.equal(find(bind, hub).callback, worker);
  const detached = await run({
    op: "bind",
    id: worker,
    parent: null,
    revision: 1,
  });
  assert.equal(detached.rows.length, 2);
  assert.deepEqual(await create()(), detached);
  const restored = await run({ op: "reset", id: worker, revision: 2 });
  assert.equal(find(restored, worker).manual, false);
  assert.equal(find(restored, worker).parent, hub);
  assert.doesNotMatch(
    readFileSync(join(dir, readdirSync(dir)[0]), "utf8"),
    /private title/,
  );
});
test("cycles through automatic edges and restore are rejected", async (t) => {
  const { run } = setup(t);
  await assert.rejects(
    run({ op: "bind", id: root, parent: worker, revision: 0 }),
    /Circular/,
  );
  await run({ op: "bind", id: worker, parent: null, revision: 0 });
  await run({ op: "bind", id: root, parent: worker, revision: 1 });
  await assert.rejects(
    run({ op: "reset", id: worker, revision: 2 }),
    /Circular/,
  );
  assert.equal((await run()).revision, 2);
});
test("stale panels cannot overwrite state and folded parents reopen on drop", async (t) => {
  const { run, create } = setup(t);
  await run({ op: "fold", ids: [root, hub], revision: 0 });
  assert.ok(find(await create()(), hub).folded);
  await assert.rejects(
    create()({ op: "fold", ids: [], revision: 0 }),
    /View changed/,
  );
  const view = await run({ op: "bind", id: worker, parent: hub, revision: 1 });
  assert.ok(flatten(view.rows).every((r) => !r.folded));
  assert.equal((await create(options(["--id", other]))()).revision, 0);
});
test("explicit cross-directory addition, binding and removal only affect this view", async (t) => {
  const { run } = setup(t);
  await assert.rejects(run({ op: "add", id: "bad", revision: 0 }));
  await assert.rejects(
    run({ op: "add", id: other.replace(/4$/, "9"), revision: 0 }),
    /not available/,
  );
  await assert.rejects(
    run({ op: "bind", id: worker, parent: other, revision: 0 }),
  );
  await run({ op: "add", id: other, revision: 0 });
  const moved = await run({ op: "bind", id: hub, parent: other, revision: 1 });
  assert.equal(find(moved, hub).parent, other);
  const removed = await run({ op: "remove", id: other, revision: 2 });
  assert.equal(find(removed, other), undefined);
  assert.equal(find(removed, hub).parent, root);
  assert.deepEqual(removed.extra, []);
});

test("pinning a nested chat keeps its parent, order, collapse and layout after reload", async (t) => {
  const { run, create } = setup(t);
  await run({ op: "fold", ids: [hub], revision: 0 });
  await run({ op: "pin", id: worker, pinned: true, revision: 1 });
  await run({ op: "pin", id: hub, pinned: true, revision: 2 });
  await run({ op: "pin", id: hub, pinned: true, revision: 3 });
  const view = await create()();
  assert.deepEqual(view.pins, [hub, worker]);
  assert.equal(find(view, worker).parent, hub);
  assert.equal(find(view, hub).folded, true);
  const next = await run({ op: "pin", id: worker, pinned: false, revision: 4 });
  assert.deepEqual(next.pins, [hub]);
  assert.equal(find(next, worker).parent, hub);
  await assert.rejects(
    run({ op: "pin", id: other, pinned: true, revision: 5 }),
  );
});
test("project pins are separate from chat pins and survive a restart", async (t) => {
  const { create } = setup(t);
  const opts = options(["--all-local", "--id", root]);
  const run = create(opts);
  await run({ op: "pin", id: worker, pinned: true, revision: 0 });
  const key = "local-" + hub;
  await run({ op: "pinProject", id: key, pinned: true, revision: 1 });
  const view = await create(opts)();
  assert.deepEqual(view.pinnedProjects, [key]);
  assert.deepEqual(view.pins, [worker]);
  const next = await run({
    op: "pinProject",
    id: key,
    pinned: false,
    revision: 2,
  });
  assert.deepEqual(next.pinnedProjects, []);
  assert.deepEqual(next.pins, [worker]);
});
test("archiving removes a pinned thread from the live view without losing its pin or parent", async (t) => {
  const { dir } = setup(t);
  let archived = false;
  const run = createHub(
    options(["--all-local"]),
    async () => forest(base.filter((x) => !archived || x.id !== worker)),
    forest,
    dir,
  );
  await run({ op: "pin", id: worker, pinned: true, revision: 0 });
  archived = true;
  assert.deepEqual((await run()).pins, []);
  archived = false;
  const view = await run();
  assert.deepEqual(view.pins, [worker]);
  assert.equal(find(view, worker).parent, hub);
});

test("add several top-level chats to a Hub atomically and unfold its path", async (t) => {
  const { run, create } = setup(t);
  await run({ op: "add", id: other, revision: 0 });
  await run({ op: "bind", id: worker, parent: null, revision: 1 });
  await run({ op: "fold", ids: [root, hub], revision: 2 });
  const add = (ids) => run({ op: "addChildren", id: hub, ids, revision: 3 });
  await assert.rejects(add([other, root]), /Circular/);
  await assert.rejects(add([other, hub]), /Invalid child/);
  await assert.rejects(add([other, "missing"]), /Invalid child/);
  await assert.rejects(add([]), /Missing chats/);
  assert.equal(find(await run(), other).parent, null);
  await add([worker, other]);
  const result = await create()();
  assert.equal(result.revision, 4);
  assert.equal(find(result, root).folded, false);
  assert.equal(find(result, hub).folded, false);
  assert.equal(find(result, worker).parent, hub);
  assert.equal(find(result, other).parent, hub);
  assert.equal(find(result, other).creator, null);
  await assert.rejects(
    run({ op: "addChildren", id: root, ids: [worker], revision: 4 }),
    /Invalid child/,
  );
});

test("a Hub survives without children and removing its label preserves links", async (t) => {
  const { run, create } = setup(t);
  await run({ op: "add", id: other, revision: 0 });
  await run({ op: "setHub", id: other, enabled: true, revision: 1 });
  const empty = await create()();
  assert.equal(find(empty, other).hub, true);
  assert.equal(find(empty, other).parent, null);
  assert.equal(find(empty, other).manual, false);
  await run({ op: "addChildren", id: other, ids: [root], revision: 2 });
  const view = await run({
    op: "setHub",
    id: other,
    enabled: false,
    revision: 3,
  });
  assert.equal(find(view, other).hub, false);
  assert.equal(find(view, root).parent, other);
  assert.equal(find(view, hub).parent, root);
});
