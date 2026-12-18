// The panel owns the layout. Only the current Hub owns its task board.
import { homedir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { randomUUID } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";

const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/;
const states = ["待决策", "进行中", "待派", "阻塞", "待核验", "完成"];
const fail = (msg) => {
  throw Error(msg);
};
function read(file) {
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch (e) {
    if (e.code === "ENOENT") return [];
    throw e;
  }
}

export function tree(rows, id) {
  const byId = new Map();
  function visit(r) {
    byId.set(r.id, r);
    r.children.forEach(visit);
  }
  rows.forEach(visit);
  const root = byId.get(id);
  if (!root) fail("当前会话不在本机账号的可见列表中，无法确定 Hub。");
  function info(r) {
    const sender = byId.get(r.callback);
    const linked =
      sender &&
      sender.creator === r.id &&
      r.rootTurn &&
      r.rootTurn === sender.turn;
    return {
      id: r.id,
      title: r.title,
      folder: r.folder,
      hub: !!r.hub,
      parent: r.parent,
      manual: !!r.manual,
      creator: r.creator,
      turn: r.turn,
      saved: r.status,
      callback: linked ? { child: sender.id, turn: sender.turn } : undefined,
      children: r.children.map(info),
    };
  }
  return info(root);
}

export function update(items, input, hub) {
  if (!hub.hub) fail("当前会话未设为 Hub。");
  const { key, state, owner, turn, summary, evidence, next } = input;
  if (
    !/^[\p{L}\p{N}._-]{1,80}$/u.test(typeof key === "string" ? key : "") ||
    !states.includes(state) ||
    typeof summary !== "string" ||
    !summary.trim()
  )
    fail("需要短任务名 key、合法 state 和摘要 summary。");
  for (const field of [summary, evidence, next])
    if (field != null && (typeof field !== "string" || field.length > 600))
      fail("摘要、证据和下一步各限 600 字。");
  const previous = items.find((t) => t.key === key);
  const child = hub.children.find((r) => r.id === owner);
  if (previous?.owner && owner === undefined)
    fail("更新需保留负责人，明确取消指派时传 null。");
  if (owner != null && !child)
    fail("负责人必须是当前 Hub 的直接子会话，请核对分组。");
  if (turn != null && (!child || typeof turn !== "string" || !uuid.test(turn)))
    fail("回合 ID 必须对应已指派的子会话。");
  if (turn && turn !== child.turn)
    fail("子会话回合已变更或不可见，请先核对最新回合。");
  if (state === "完成" && child && child.saved !== "completed")
    fail("子会话当前回合未完成，不能验收。");
  if (state === "完成" && (!evidence?.trim() || (child && !turn)))
    fail("完成需要核验依据，子会话任务还需要核验过的回合 ID。");
  if (
    previous?.state === "完成" &&
    previous.turn &&
    turn === previous.turn &&
    owner === previous.owner &&
    state !== "完成"
  )
    fail("同一回合已验收，不能用旧回报退回状态。");
  const task = { key, state, owner, turn, summary, evidence, next };
  if (previous) {
    const { updated, ...fields } = previous;
    if (JSON.stringify(fields) === JSON.stringify(task)) return items;
  }
  return [
    ...items.filter((t) => t.key !== key),
    { ...task, updated: new Date().toISOString() },
  ];
}

export function board(items, hub) {
  const checked = new Set(
    items.filter((t) => t.owner && t.turn).map((t) => t.owner + "/" + t.turn),
  );
  return items
    .map((t) => {
      const child = hub.children.find((r) => r.id === t.owner);
      const check = !t.owner
        ? undefined
        : !child
          ? "已移出或不可见"
          : !child.turn
            ? "回合未知"
            : child.turn !== t.turn &&
                !(t.state === "完成" && checked.has(t.owner + "/" + child.turn))
              ? "有未核对回合"
              : undefined;
      return { ...t, check };
    })
    .sort((a, b) => states.indexOf(a.state) - states.indexOf(b.state));
}

function record(dir, file, hub) {
  const input = JSON.parse(readFileSync(0, "utf8"));
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const lock = file + ".lock";
  const tmp = file + "." + randomUUID();
  writeFileSync(lock, "", { flag: "wx", mode: 0o600 });
  try {
    const before = read(file);
    const after = update(before, input, hub);
    if (after !== before) {
      writeFileSync(tmp, JSON.stringify(after, null, 2) + "\n", {
        flag: "wx",
        mode: 0o600,
      });
      renameSync(tmp, file);
    }
    return { changed: before !== after, key: input.key, state: input.state };
  } finally {
    try {
      unlinkSync(tmp);
    } catch (e) {
      if (e.code !== "ENOENT") throw e;
    } finally {
      unlinkSync(lock);
    }
  }
}

// A routing preference stays local to one parent. Ignore stale links after
// detaching, reparenting, archiving, or promoting a worker to a Hub.
export function routing(hub, dir) {
  const assigned = (parent) =>
    uuid.test(parent || "") ? read(join(dir, parent + ".json")).child : null;
  if (!hub.hub && hub.parent && assigned(hub.parent) === hub.id)
    return { role: "triage", parent: hub.parent };
  if (!hub.hub) return { role: "chat" };
  const target = assigned(hub.id);
  const child = hub.children.find((c) => !c.hub && c.id === target);
  return { role: "hub", triageId: child?.id ?? null };
}

function bindTriage(dir, parent, child) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = join(dir, parent + ".json");
  const tmp = file + "." + randomUUID();
  try {
    writeFileSync(tmp, JSON.stringify({ child }) + "\n", {
      flag: "wx",
      mode: 0o600,
    });
    renameSync(tmp, file);
  } finally {
    if (existsSync(tmp)) unlinkSync(tmp);
  }
}

async function main() {
  const op = process.argv[2] || "todo";
  const childId = process.argv[3];
  if (
    !["todo", "enable", "record", "triage"].includes(op) ||
    (op === "triage"
      ? process.argv.length !== 4 || !uuid.test(childId)
      : process.argv.length > 3)
  )
    fail(
      "用法为 node hub.mjs [todo|enable|record|triage 子会话ID]，record 从标准输入读取一条 JSON。",
    );
  const id = process.env.CODEX_THREAD_ID;
  if (!uuid.test(id || "")) fail("无法识别 CODEX_THREAD_ID，不猜测父会话。");
  const home = homedir();
  const resources = [
    "/Applications/Uranus.app/Contents/Resources/SessionHub",
    join(home, "Applications/Uranus.app/Contents/Resources/SessionHub"),
    join(home, "Applications/Session Hub.app/Contents/Resources"),
  ].find((dir) =>
    ["codex-tree.js", "session-hub.js"].every((f) => existsSync(join(dir, f))),
  );
  if (!resources) fail("未找到 Uranus 或旧版 Session Hub 会话模块。");
  const { appServer, forest, options, snapshot } = await import(
    pathToFileURL(join(resources, "codex-tree.js"))
  );
  const { createHub } = await import(
    pathToFileURL(join(resources, "session-hub.js"))
  );
  const spec = read(
    join(home, ".local/share/codex-session-hub/plugins/session-hub/.mcp.json"),
  ).mcpServers?.["session-hub"];
  const args = Array.isArray(spec?.args) ? spec.args.slice(1) : [];
  const valid =
    args.length % 2 === 0 &&
    args.every(
      (v, i) =>
        typeof v === "string" && (i % 2 || v === "--id" || v === "--cwd"),
    );
  const scope = options([...(valid ? args : []), "--all-local"]);
  const cli = ["ChatGPT", "Codex"]
    .map(
      (name) =>
        "/Applications/" + name + ".app/Contents/Resources/codex-cli/bin/codex",
    )
    .find((f) => existsSync(f));
  if (!cli) fail("未找到桌面端内置 Codex CLI。");
  process.env.SESSION_HUB_CODEX = cli;
  const api = appServer();
  let base;
  try {
    await api.start();
    base = await snapshot(api.request, scope);
  } finally {
    api.close();
  }
  const layout = createHub(scope, async () => base, forest);
  const view = await layout();
  let hub = tree(view.rows, id);
  if (op === "enable" && !hub.hub) {
    const saved = await layout({
      op: "setHub",
      id,
      enabled: true,
      revision: view.revision,
    });
    hub = tree(saved.rows, id);
  }
  const dir = join(
    process.env.CODEX_HOME || join(home, ".codex"),
    "session-hub",
    "boards",
  );
  const routes = join(dir, "..", "triage");
  if (op === "triage") {
    const route = routing(hub, routes);
    if (route.role !== "hub") fail("只有协调 Hub 可以指定杂项排查会话。");
    const child = hub.children.find((c) => c.id === childId);
    if (!child) fail("杂项排查必须是当前 Hub 的直接子会话。");
    if (route.triageId && route.triageId !== childId)
      fail("已有杂项排查会话，不能重复绑定。");
    if (child.hub) fail("请指定普通子会话，已有 Hub 不会自动降级。");
    if (!route.triageId) bindTriage(routes, id, childId);
  }
  const file = join(dir, id + ".json");
  const result =
    op === "record"
      ? record(dir, file, hub)
      : {
          routing: routing(hub, routes),
          thread: hub,
          tasks: board(read(file), hub),
        };
  console.log(JSON.stringify(result, null, 2));
}

if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(process.argv[1]).href
) {
  main().catch((e) => {
    console.error(e.message);
    process.exitCode = 1;
  });
}
