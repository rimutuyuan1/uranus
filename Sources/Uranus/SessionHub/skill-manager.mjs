// Install only this bundle's allowlisted files, never paths supplied by WebKit.
import { createHash, randomUUID } from "node:crypto";
import {
  copyFileSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const source = fileURLToPath(new URL("./Skill/hub/", import.meta.url));
const payload = ["SKILL.md", "agents/openai.yaml", "scripts/hub.mjs"];
const marker = ".uranus-hub.json";
const version = "1.1.0";
function stat(path) {
  try {
    return lstatSync(path);
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
}
function directory(path) {
  if (!stat(path)) mkdirSync(path, { mode: 0o700 });
  if (!stat(path)?.isDirectory()) throw Error("unsafe directory");
}
function digest(dir) {
  const hash = createHash("sha256");
  for (const name of payload) {
    const file = join(dir, name);
    if (!stat(file)?.isFile()) throw Error("not a regular file");
    hash.update(name).update("\0").update(readFileSync(file)).update("\0");
  }
  return hash.digest("hex");
}
function inspect(dir) {
  const info = stat(dir);
  if (!info) return { state: "absent" };
  try {
    if (!info.isDirectory() || !stat(join(dir, marker))?.isFile())
      throw Error();
    const expected = [marker, ...payload, "agents", "scripts"];
    for (const name of ["", "agents", "scripts"]) {
      const path = join(dir, name);
      if (
        !stat(path)?.isDirectory() ||
        readdirSync(path).some((f) => !expected.includes(join(name, f)))
      )
        throw Error();
    }
    const meta = JSON.parse(readFileSync(join(dir, marker), "utf8"));
    if (
      meta.owner !== "Uranus" ||
      !/^\d+\.\d+\.\d+$/.test(meta.version) ||
      meta.digest !== digest(dir)
    )
      throw Error();
    const installed = meta.version;
    const newer = installed.localeCompare(version, "en", { numeric: true }) > 0;
    return {
      state: newer
        ? "newer"
        : installed === version && meta.digest === digest(source)
          ? "current"
          : "update",
      installed,
    };
  } catch {
    return { state: "custom" };
  }
}

export function manageSkill(home, op = "status") {
  const skills = join(home, "skills"),
    target = join(skills, "hub");
  const state = join(home, "session-hub"),
    backups = join(state, "skill-backups");
  const previous = join(backups, "previous");
  const status = () => ({
    ...inspect(target),
    version,
    canRestore: ["current", "newer", "update"].includes(
      inspect(previous).state,
    ),
  });
  if (op === "status") return status();
  if (!["install", "update", "uninstall", "restore"].includes(op))
    throw Error("unknown operation");
  directory(home);
  directory(skills);
  directory(state);
  directory(backups);
  const lock = join(backups, "lock");
  mkdirSync(lock, { mode: 0o700 });
  const stage = join(backups, "staging-" + randomUUID());
  const older = join(backups, "older-" + randomUUID());
  let stashed = false,
    moved = false,
    restoring = false;
  try {
    const before = status();
    const ok =
      op === "install"
        ? before.state === "absent"
        : op === "update"
          ? before.state === "update"
          : op === "uninstall"
            ? ["current", "update"].includes(before.state)
            : before.canRestore &&
              ["absent", "current", "update"].includes(before.state);
    if (!ok) throw Error("protected or changed");
    if (op === "restore") {
      renameSync(previous, stage);
      restoring = true;
    } else if (op !== "uninstall") {
      directory(stage);
      directory(join(stage, "agents"));
      directory(join(stage, "scripts"));
      for (const name of payload)
        copyFileSync(join(source, name), join(stage, name));
      writeFileSync(
        join(stage, marker),
        JSON.stringify({ owner: "Uranus", version, digest: digest(stage) }),
        { mode: 0o600 },
      );
      if (inspect(stage).state !== "current") throw Error("invalid package");
    }
    if (before.state !== "absent") {
      if (stat(previous)) {
        renameSync(previous, older);
        stashed = true;
      }
      if (inspect(target).state !== before.state) throw Error("changed");
      renameSync(target, previous);
      moved = true;
    }
    if (op !== "uninstall") {
      if (stat(target)) throw Error("changed");
      renameSync(stage, target);
    }
  } catch (error) {
    if (moved && !stat(target)) renameSync(previous, target);
    if (stashed && !stat(previous)) renameSync(older, previous);
    if (restoring && !stat(previous)) renameSync(stage, previous);
    throw error;
  } finally {
    if (!restoring) rmSync(stage, { recursive: true, force: true });
    rmSync(lock, { recursive: true, force: true });
  }
  return status();
}
