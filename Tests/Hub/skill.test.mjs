import { test } from "node:test";
import assert from "node:assert/strict";
import {
  mkdtempSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
  rmSync,
  existsSync,
  symlinkSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { manageSkill } from "../../Sources/Uranus/SessionHub/skill-manager.mjs";
import { routing } from "../../Sources/Uranus/SessionHub/Skill/hub/scripts/hub.mjs";

function setup(t) {
  const home = mkdtempSync(join(tmpdir(), "uranus-skill-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const folder = join(home, "skills/hub");
  return { home, folder, run: (op) => manageSkill(home, op) };
}

test("skill install is opt-in, update is reversible and uninstall keeps boards", (t) => {
  const { home, folder, run } = setup(t);
  assert.equal(run("status").state, "absent");
  assert.equal(existsSync(join(home, "skills")), false);
  assert.equal(run("install").state, "current");
  assert.throws(() => run("install"));
  const board = join(home, "session-hub/boards");
  mkdirSync(board);
  writeFileSync(join(board, "test"), "keep");
  const file = join(folder, ".uranus-hub.json");
  const meta = JSON.parse(readFileSync(file));
  writeFileSync(file, JSON.stringify({ ...meta, version: "0.9.0" }));
  assert.equal(run("status").state, "update");
  assert.equal(run("update").state, "current");
  assert.equal(run("restore").installed, "0.9.0");
  assert.equal(run("restore").state, "current");
  assert.equal(run("uninstall").canRestore, true);
  assert.equal(existsSync(folder), false);
  assert.equal(run("restore").state, "current");
  assert.equal(readFileSync(join(board, "test"), "utf8"), "keep");
});
test("an unmanaged skill cannot be replaced, removed or restored over", (t) => {
  const { folder, run } = setup(t);
  run("install");
  run("uninstall");
  mkdirSync(folder);
  writeFileSync(join(folder, "SKILL.md"), "personal");
  assert.equal(run("status").state, "custom");
  for (const op of ["install", "update", "restore", "uninstall"])
    assert.throws(() => run(op));
  assert.equal(readFileSync(join(folder, "SKILL.md"), "utf8"), "personal");
});
test("preserve edited, extended or linked installs and refuse downgrades", (t) => {
  const { home, folder, run } = setup(t);
  run("install");
  const manifest = join(folder, ".uranus-hub.json");
  const old = readFileSync(manifest);
  writeFileSync(
    manifest,
    JSON.stringify({ ...JSON.parse(old), version: "9.0.1" }),
  );
  assert.equal(run("status").state, "newer");
  assert.throws(() => run("update"));
  writeFileSync(manifest, old);
  const extra = join(folder, "notes");
  writeFileSync(extra, "preserve");
  assert.equal(run("status").state, "custom");
  assert.throws(() => run("uninstall"));
  rmSync(extra);
  writeFileSync(join(folder, "SKILL.md"), "edited");
  assert.throws(() => run("uninstall"));
  rmSync(folder, { recursive: true });
  symlinkSync(home, folder);
  assert.equal(run("status").state, "custom");
  assert.throws(() => run("install"));
});
test("triage stays an ordinary child and never routes recursively", (t) => {
  const { home } = setup(t);
  const id = "00000000-0000-4000-8000-000000000001",
    child = "00000000-0000-4000-8000-000000000002";
  const worker = { id: child, hub: false, parent: id, children: [] };
  writeFileSync(join(home, id + ".json"), JSON.stringify({ child }));
  assert.equal(
    routing({ id, hub: true, children: [worker] }, home).triageId,
    child,
  );
  assert.equal(routing(worker, home).role, "triage");
  assert.equal(routing({ id, hub: true, children: [] }, home).triageId, null);
});
