import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

const script = readFileSync("sidebar/main.js", "utf8")

// Load the same standalone script as cmux, with fresh signals for each test.
function sidebar(host: Record<string, unknown> = {}) {
  function signal<T>(value: T) {
    return [
      () => value,
      (next: T) => {
        value = next
      }
    ]
  }
  return runInNewContext(
    `${script}
    ;({ app: globalThis.__cmuxAppExports, workspaceRows, chatPreview, repositories, sample, newYear })
  `,
    { signal, ...host }
  )
}

test("cmux can resolve both views and both commands", () => {
  const { app } = sidebar()
  for (const name of ["renderProjects", "renderSection", "projectCard", "report"]) {
    assert.equal(typeof app[name], "function", name)
  }
})

test("only the first nine workspaces in this window get shortcuts", () => {
  const { workspaceRows } = sidebar()
  const ids = Array.from("abcdefghijk")
  const spaces = ids.map((id) => ({ id, name: id }))
  const order = ["missing", "b", "b", "a", ...ids.slice(2, 10)]
  const rows: { space: string; shortcut: string }[] = workspaceRows(spaces, order)
  const labels = Array.from(rows, (row) => row.space + row.shortcut)
  assert.deepEqual(labels, ["b1", "a2", "c3", "d4", "e5", "f6", "g7", "h8", "i9", "j", "k"])
})

test("chat previews omit duplicate snippets and show the elapsed time", () => {
  const { chatPreview } = sidebar()
  const chat = { title: " Build log ", preview: "Build\nlog", updated: 1, project: "Kit" }
  assert.equal(chatPreview(chat, 3_600_001), "Build log   ·   1h\n\nKit   ·   Local")
})

test("focus-only reports update local repository names without replacing a sample", () => {
  const { app, sample, repositories } = sidebar()
  app.report({ usage: "25,80" })
  const previous = sample()
  const path = "/Users/example/kit"
  const usage = JSON.stringify([null, "ws", null, { [path]: "org/kit" }, null, []])
  assert.equal(app.report({ usage }).ok, true)
  assert.equal(sample(), previous)
  assert.equal(repositories()[path], "org/kit")
})

test("invalid monitor readings leave the last valid sample intact", () => {
  const { app, sample } = sidebar()
  app.report({ usage: "0,100" })
  for (const usage of ["-1,0", "1,101", "NaN,50", "1", "1,", ",2", "1,2,3"]) {
    assert.throws(() => app.report({ usage }), /Invalid usage/)
  }
  assert.deepEqual(structuredClone(sample().history), [{ cpu: 0, ram: 100 }])
})

test("project cards group chats by host and update pins and limits independently", () => {
  const chats = Array.from({ length: 6 }, (_, i) => ({ id: String(i), cwd: "/kit" }))
  const { app } = sidebar({
    computed: (read: () => unknown) => read,
    effect: (run: () => void) => run(),
    cmux: {
      timer: { every() {} },
      watch: (name: string) => ({
        value: () => (name === "chat.list" ? [...chats, { id: "remote", cwd: "/kit", machine: "dev" }] : [])
      })
    },
    VStack() {},
    ForEach() {}
  })
  app.renderProjects({ keep: () => [() => null, () => {}] })
  const projects = (action: string, key: string) => JSON.parse(app.projectCard({ action, key }).projects)
  const [remote, local] = projects("pin", "dev|/kit")
  assert.equal(remote.path, "dev:/kit")
  assert.equal(remote.pinned, true)
  assert.equal(local.count, 6)
  assert.equal(local.limit, 5)
  assert.equal(projects("all", "|/kit")[1].limit, 6)
  assert.equal(projects("five", "|/kit")[1].limit, 5)
})

test("the holiday greeting lasts one local day and the countdown rolls over", () => {
  const { newYear } = sidebar()
  assert.equal(newYear(new Date(2030, 11, 31, 23, 59).getTime()), 2031)
  assert.equal(newYear(new Date(2031, 0, 1, 18).getTime()), 2031)
  assert.equal(newYear(new Date(2031, 0, 2).getTime()), 2032)
})
