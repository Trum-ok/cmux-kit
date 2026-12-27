import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

interface Folder {
  key: string
  kind: string
  title: string
  pinned: boolean
  limit: number
}

function twoWindows() {
  function signal<T>(value: T) {
    return [() => value, (next: T) => { value = next }]
  }
  const views: (() => Folder[])[] = []
  const effects: (() => void)[] = []
  const app = runInNewContext(readFileSync("sidebar/main.js", "utf8") + "\n;globalThis.__cmuxAppExports", {
    signal,
    computed: (fn: () => unknown) => fn,
    effect: (fn: () => void) => { effects.push(fn); fn() },
    cmux: {
      timer: { every() {} },
      watch: (name: string) => ({
        status: () => "ready",
        value: () => name !== "chat.list" ? [] :
          Array.from({ length: 7 }, (_, i) => ({ id: String(i), cwd: "/shared" }))
      })
    },
    VStack() {},
    ForEach({ items }: { items: () => Folder[] }) { views.push(items) }
  })
  function report(ids: string[]) {
    const windows = ids.map((id) => ({
      id, space: id, workspaces: [id], chat: "chat-" + id,
      details: { id: "chat-" + id, title: "Chat", cwd: "/" + id + "/kit" }
    }))
    app.report({ usage: JSON.stringify([null, null, null, null, null, windows]) })
    effects.forEach((run) => run())
  }
  report(["alpha", "beta"])
  for (const id of ["alpha", "beta"]) app.renderProjects({ keep: () => signal(id) })
  function cards(action: string, key?: string): { key: string; name: string }[] {
    return JSON.parse(app.projectCard({ action, key }).projects)
  }
  return { views, cards, report }
}

test("card settings reach both windows including projects absent from the last mounted view", () => {
  const { cards, views } = twoWindows()
  cards("pin", "|/alpha/kit")
  cards("pin", "|/shared")
  cards("all", "|/shared")
  assert.equal(views[0]().find((r) => r.key === "|/alpha/kit")?.pinned, true)
  for (const view of views) {
    const row = view().find((r) => r.key === "|/shared")
    assert.equal(row?.limit, 7)
    assert.equal(row?.pinned, true)
  }
})

test("same-name project rows have unique native card matches and closed windows are dropped", () => {
  const { views, cards, report } = twoWindows()
  const list = cards("show")
  assert.equal(list.length, 3)
  assert.equal(new Set(list.map((r) => r.name)).size, 3)
  for (const view of views) {
    for (const row of view().filter((r) => r.kind === "folder")) {
      assert.deepEqual(list.filter((item) => item.name === row.title).map((item) => item.key), [row.key])
    }
  }
  report(["beta"])
  assert.throws(() => cards("pin", "|/alpha/kit"), /Project unavailable/)
  assert.equal(cards("show").find((r) => r.key === "|/beta/kit")?.name, "kit")
})
