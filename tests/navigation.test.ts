import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

const script = readFileSync("sidebar/main.js", "utf8")

function setup() {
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
        timer: { after(ms: number, run: () => void) { timers.push({ at: now + ms, run }) } },
        toast({ message }: { message: string }) { warnings.push(message) }
      }
    }
  )
  function advance(ms: number) {
    now += ms
    while (timers.length && timers[0].at <= now) timers.shift()!.run()
  }
  function snapshot(space = "a", workspaces = ["a", "b"], chat: string | null = null) {
    const list = [{ id: "w", space, chat, workspaces }]
    const result = report({ usage: JSON.stringify([null, space, chat, null, null, list]) })
    effects.forEach((run) => run())
    return JSON.parse(result.navigation || "[]")
  }
  snapshot()
  const navigation = createNavigation(() => windows()[0], {})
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
