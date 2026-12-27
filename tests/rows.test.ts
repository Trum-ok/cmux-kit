import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

interface Row {
  id: string
  renderKey: string
  title?: string
  working?: boolean
}

function mount() {
  const chats = ["a", "b", "c"].flatMap((project) =>
    Array.from({ length: 12 }, (_, i) => ({
      id: project + i, cwd: "/" + project, state: "idle", title: project
    }))
  )
  const signal = <T>(x: T) => [() => x, (y: T) => { x = y }]
  const effects: (() => void)[] = []
  let rows!: () => Row[]
  const { renderProjects, resize, pin, cardFolders } = runInNewContext(
    readFileSync("sidebar/main.js", "utf8") + "\n;({ renderProjects, resize, pin, cardFolders })",
    {
      signal,
      computed: (fn: () => unknown) => fn,
      effect(fn: () => void) { effects.push(fn); fn() },
      cmux: {
        timer: { every() {} },
        watch: (name: string) => ({ value: () => name === "chat.list" ? chats : [{ id: "w", name: "W" }] })
      },
      VStack() {},
      ForEach({ items }: { items: () => Row[] }) { rows = items }
    }
  )
  renderProjects({ keep: () => signal(null) })
  function keys() {
    const list = rows()
    assert.equal(new Set(list.map((r) => r.renderKey)).size, list.length)
    return new Map(list.map((r) => [r.id, r.renderKey]))
  }
  return { keys, rows, chats, resize, pin, cardFolders, update: () => effects.forEach((fn) => fn()) }
}

test("showing five more chats and collapsing a project preserve all surviving keys", () => {
  const { keys, resize } = mount()
  const initial = keys()
  resize({ "|/a": 10 })
  const expanded = keys()
  assert.equal(expanded.size, initial.size + 5)
  for (const [id, key] of initial) assert.equal(expanded.get(id), key, id)
  resize({ "|/a": 0 })
  const closed = keys()
  assert.equal(closed.size, expanded.size - 11)
  for (const [id, key] of closed) assert.equal(expanded.get(id), key, id)
  resize({ "|/a": 5 })
  assert.notEqual(keys().get("chat-a0"), initial.get("chat-a0"))
})

test("pinning rebuilds both sides of a move while preserving unrelated projects and sections", () => {
  const { keys, pin } = mount()
  const initial = keys()
  pin({ "|/b": true })
  const pinned = keys()
  for (const id of ["folder-|/a", "folder-|/b", "chat-a0", "chat-b4", "more-|/a"]) {
    assert.notEqual(pinned.get(id), initial.get(id), id)
  }
  for (const id of ["space-w", "Projects", "folder-|/c", "chat-c4", "Recents"]) {
    assert.equal(pinned.get(id), initial.get(id), id)
  }
})

test("a reversal rebuilds the middle row even if its absolute position stays the same", () => {
  const { keys, chats } = mount()
  const initial = keys()
  ;[chats[0], chats[2]] = [chats[2], chats[0]]
  const reversed = keys()
  for (const id of ["chat-a0", "chat-a1", "chat-a2"]) assert.notEqual(reversed.get(id), initial.get(id))
  assert.equal(reversed.get("chat-a3"), initial.get("chat-a3"))
})

test("chat updates keep keys and shared metadata when only text or badges change", () => {
  const { keys, rows, chats, update, cardFolders } = mount()
  const initial = keys()
  const cards = cardFolders()
  chats[0].state = "working"
  chats[0].title = "Updated"
  update()
  assert.equal(cardFolders(), cards)
  assert.deepEqual(keys(), initial)
  const row = rows().find((r) => r.id === "chat-a0")
  assert.equal(row?.working, true)
  assert.equal(row?.title, "Updated")
  chats.pop()
  update()
  assert.notEqual(cardFolders(), cards)
})
