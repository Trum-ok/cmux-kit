import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { setImmediate } from "node:timers/promises"
import { runInNewContext } from "node:vm"

const script = readFileSync("sidebar/main.js", "utf8")

function model(host: Record<string, unknown> = {}) {
  function signal<T>(value: T) {
    return [() => value, (next: T) => { value = next }]
  }
  return runInNewContext(
    script + "\n;({ groupProjects, watchNewFolders, renderProjects })",
    { signal, ...host }
  )
}

test("a late terminal reply cannot replace a reopened folder or leak into a reused workspace ID", async () => {
  const replies: ((rows: { cwd: string }[]) => void)[] = []
  const timers: (() => void)[] = []
  let update!: () => void
  const { watchNewFolders, groupProjects } = model({
    effect(run: () => void) { update = run },
    cmux: {
      terminal: { list: () => new Promise<{ cwd: string }[]>((resolve) => replies.push(resolve)) },
      timer: { after: (_ms: number, fn: () => void) => timers.push(fn) }
    }
  })
  let spaces: { id: string }[] = []
  const added = watchNewFolders({ value: () => spaces })
  function open(...ids: string[]) {
    spaces = ids.map((id) => ({ id }))
    update()
  }
  open()
  open("old")
  open("new")
  open("new", "old")
  replies[1]([{ cwd: "/kit" }])
  replies[0]([{ cwd: "/kit" }])
  await setImmediate()
  const folders = () => groupProjects(spaces, [], null, added(), null).folders
  assert.equal(folders().get("|/kit").space, "new")
  replies[2]([])
  await setImmediate()
  open()
  assert.equal(added().length, 0)
  timers[0]()
  assert.equal(replies.length, 3)
})

test("grouping resolves workspace aliases and separates remote chats from a new local folder", () => {
  const { groupProjects } = model()
  const spaces = [{ id: "w", extra: { key: "alias" }, pinned: true }, { id: "other" }]
  const chats = [
    { id: "closed", cwd: "/kit", machine: "dev", updated_ms: 100 },
    { id: "open", cwd: "/kit", machine: "dev", workspace: "alias" }
  ]
  const added = [{ id: "w", path: "/previous" }, { id: "other", path: "/kit" }]
  const { folders, recent } = groupProjects(spaces, chats, { id: "focused" }, added, null)
  assert.equal(folders.size, 2)
  assert.equal(folders.get("|/kit").space, "other")
  assert.equal(folders.get("dev|/kit").items[0].chat, "open")
  assert.equal(folders.get("dev|/kit").pinned, true)
  assert.equal(recent[0].chat, "focused")
})

test("workspace and section rows leave the loading, empty and error indicators reachable", () => {
  let status = "loading"
  const chats: { id: string; harness?: string }[] = [{ id: "hidden", harness: "chief" }]
  const { renderProjects } = model({
    computed: (read: () => unknown) => read,
    effect: (run: () => void) => run(),
    cmux: {
      timer: { every() {} },
      watch: (name: string) => ({
        value: () => name === "chat.list" ? chats : [{ id: "w", name: "Workspace" }],
        status: () => status
      })
    },
    VStack: (_layout: unknown, children: unknown[]) => children,
    ForEach() {},
    ZStack: ([text]: unknown[]) => text,
    Rectangle: () => ({ fill: () => ({ frame() {} }) }),
    ProgressView: () => "loading",
    Text: (label: () => string) => ({ color: label })
  })
  const [indicator] = renderProjects({ keep: () => [() => null, () => {}] })
  assert.equal(indicator(), "loading")
  status = "error"
  assert.equal(indicator(), "Chats unavailable")
  status = "ready"
  assert.equal(indicator(), "No chats")
  chats.push({ id: "visible" })
  assert.equal(indicator(), null)
})
