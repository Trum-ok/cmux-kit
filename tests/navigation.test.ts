import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

const script = readFileSync("sidebar/main.js", "utf8")

function setup(run?: (name: string, args: { workspace: string }) => Promise<unknown>) {
  let now = 0
  const timers: { at: number; run: () => void }[] = []
  const effects: (() => void)[] = []
  const warnings: string[] = []
  const { report, createNavigation, windows } = runInNewContext(
    script + "\n;({ report, createNavigation, windows })",
    {
      Date: { now: () => now },
      signal<T>(value: T) {
        return [() => value, (next: T) => { value = next }]
      },
      computed: (read: () => unknown) => read,
      effect(run: () => void) { effects.push(run) },
      cmux: {
        actions: { run },
        timer: { after(ms: number, run: () => void) { timers.push({ at: now + ms, run }) } },
        toast({ message }: { message: string }) { warnings.push(message) }
      }
    }
  )
  function advance(ms: number) {
    now += ms
    while (timers.length && timers[0].at <= now) timers.shift()!.run()
  }
  function snapshot(space = "a", workspaces = ["a", "b"], chat: string | null = null, multi = false) {
    const list = [{ id: "w", space, chat, workspaces }]
    if (multi) list.push({ id: "other", space: "c", chat: null, workspaces: ["c"] })
    const result = report({ usage: JSON.stringify([null, space, chat, null, null, list]) })
    effects.forEach((run) => run())
    return JSON.parse(result.navigation || "[]")
  }
  snapshot()
  const navigation = createNavigation(() => windows()[0], {
    value: () => run ? [{ id: "a" }, { id: "b", extra: { key: "local-b" } }] : null
  })
  return { advance, snapshot, warnings, report, ...navigation }
}

test("a delayed monitor gets the last click once, even after a manual meter sample", async () => {
  const ui = setup()
  await ui.activate({ space: "b" })
  await ui.activate({ chat: "latest" })
  ui.advance(2500)
  assert.equal(ui.report({ usage: "10,25" }).navigation, undefined)
  assert.deepEqual(ui.snapshot(), [{ window: "w", chat: "latest", at: 0 }])
  assert.deepEqual(ui.snapshot("b", ["b", "a"], "latest"), [])
  ui.advance(5000)
  assert.equal(ui.warnings.length, 0)
})

test("reordering workspaces does not acknowledge an unsuccessful click", async () => {
  const ui = setup()
  await ui.activate({ space: "b" })
  assert.equal(ui.snapshot("a", ["b", "a"]).length, 1)
  assert.equal(ui.selection().space, "b")
  ui.advance(5000)
  assert.equal(ui.selection().space, "a")
  assert.equal(ui.warnings.length, 1)
})

test("expired clicks never replay and a stopped monitor gives immediate feedback", async () => {
  const ui = setup()
  await ui.activate({ space: "b" })
  ui.advance(5000)
  assert.deepEqual(ui.snapshot(), [])
  ui.advance(16000)
  ui.report({ usage: "20,25" })
  await ui.activate({ space: "b" })
  assert.match(ui.warnings[1], /offline/)
  assert.deepEqual(ui.snapshot(), [])
  await ui.activate({ space: "b" })
  assert.equal(ui.snapshot().length, 1)
})

test("a local switch dispatches within the gesture, highlights and waits for actual focus", async () => {
  const calls: string[] = []
  const ui = setup(async (name, args) => calls.push(name, args.workspace))
  const action = ui.activate({ space: "b" })
  assert.deepEqual(calls, ["goToWorkspace", "local-b"])
  assert.equal(ui.selection().space, "b")
  await action
  assert.deepEqual(ui.snapshot("a"), [])
  assert.equal(ui.selection().space, "b")
  await ui.activate({ space: "b" })
  assert.deepEqual(ui.snapshot("b"), [])
  assert.equal(ui.selection().id, "w")
  await ui.activate({ space: "a" })
  assert.deepEqual(calls, ["goToWorkspace", "local-b", "goToWorkspace", "a"])
  assert.deepEqual(ui.snapshot("a"), [])
  ui.advance(5000)
  assert.deepEqual(ui.warnings, [])
})

test("chats, transfers, multiple windows and stale ownership keep explicit monitor targeting", async () => {
  for (const scenario of ["chat", "transfer", "multi", "stale", "missing"]) {
    const calls: string[] = []
    const ui = setup(async (name) => calls.push(name))
    ui.snapshot("a", scenario === "transfer" ? ["a"] : ["a", "b", "c"], null, scenario === "multi")
    if (scenario === "stale") ui.advance(6100)
    const target = scenario === "chat"
      ? { space: "b", chat: "session", host: "dev" }
      : { space: scenario === "missing" ? "c" : "b" }
    await ui.activate(target)
    assert.deepEqual(calls, [], scenario)
    assert.deepEqual(ui.snapshot(), [{ ...target, window: "w", at: scenario === "stale" ? 6100 : 0 }])
  }
})

test("return clicks survive stale focus while the previous selection is in flight", async () => {
  for (const direct of [false, true]) {
    const calls: string[] = []
    const ui = setup(direct ? async (name) => calls.push(name) : undefined)
    await ui.activate({ space: "b" })
    assert.equal(ui.snapshot("a").length, direct ? 0 : 1)
    await ui.activate({ space: "a" })
    assert.deepEqual(ui.snapshot("a"), [{ window: "w", space: "a", at: 0 }])
    assert.deepEqual(ui.snapshot("b"), [])
    assert.equal(ui.selection().space, "a")
    assert.deepEqual(ui.snapshot("a"), [])
    assert.equal(ui.selection().id, "w")
    assert.equal(calls.length, direct ? 1 : 0)
    ui.advance(5000)
    assert.deepEqual(ui.warnings, [])
  }
})

test("only explicit permission errors reroute a direct switch through the monitor", async () => {
  const denied = setup(async () => { throw Error("Missing scope actions:run") })
  await denied.activate({ space: "b" })
  assert.deepEqual(denied.snapshot(), [{ window: "w", space: "b", at: 0 }])
  assert.deepEqual(denied.snapshot("b"), [])
  assert.deepEqual(denied.warnings, [])

  const failed = setup(async () => { throw Error("Action timed out") })
  await failed.activate({ space: "b" })
  assert.deepEqual(failed.snapshot(), [])
  assert.match(failed.warnings[0], /timed out/)
})
