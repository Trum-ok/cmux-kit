interface ChatItem {
  id: string
  chat: string
  space?: string
  host?: string
  preview?: string
  updated?: number
  project?: string
  title: string
  working: boolean
  unread?: boolean
  active: boolean
}

interface Project {
  key: string
  path: string
  name: string
  host?: string
  items: ChatItem[]
  space?: string
  pinned: boolean
}

interface AddedFolder {
  id: string
  path: string
}

// New workspaces can arrive before the terminal has a working directory.
function watchNewFolders(spaces: Watch<Workspace>) {
  const [added, setAdded] = signal<AddedFolder[]>([])
  const tracked = new Map<string, AddedFolder>()
  let known: Set<string> | null = null

  function publish() {
    // Prefer newer workspaces for a shared path regardless of reply order.
    setAdded(Array.from(tracked.values()).filter((folder) => folder.path).reverse())
  }

  async function readFolder(folder: AddedFolder, attempt = 0): Promise<void> {
    const current = () => tracked.get(folder.id) === folder
    if (!current()) return
    try {
      const terminals = await cmux.terminal.list({ workspace: folder.id })
      if (!current()) return
      const path = terminals.find((t) => t.cwd)?.cwd
      if (path) {
        folder.path = path
        publish()
      } else if (attempt < 4) {
        cmux.timer.after(500, () => readFolder(folder, attempt + 1))
      }
    } catch (e) {
      if (current())
        cmux.toast({ title: "Could not find the project folder", message: errorMessage(e), tone: "warning" })
    }
  }

  effect(() => {
    const list = spaces.value()
    if (!list) return
    const before = known
    known = new Set(list.map((w) => w.id))
    if (!before) return
    let removed = false
    for (const id of tracked.keys()) {
      if (known.has(id)) continue
      tracked.delete(id)
      removed = true
    }
    if (removed) publish()
    for (const w of list) {
      if (before.has(w.id) || w.extra?.kind === "home") continue
      const folder = { id: w.id, path: "" }
      tracked.set(w.id, folder)
      readFolder(folder)
    }
  })
  return added
}

function groupProjects(
  all: Workspace[],
  chats: Chat[],
  missing: Chat | null,
  added: AddedFolder[],
  pinnedProject: string | null
) {
  const ws = new Map<string, Workspace>(all.map((w) => [w.id, w]))
  for (const w of all) if (w.extra?.key) ws.set(w.extra.key, w)
  const folders = new Map<string, Project>(),
    recent: ChatItem[] = []
  const list: Chat[] = [...chats].sort(
    (a, b) => Number(b.updated_ms || 0) - Number(a.updated_ms || 0)
  )
  if (missing) list.unshift(missing)
  const occupied = new Set<string>()
  for (const c of list) {
    const w = c.workspace ? ws.get(c.workspace) : undefined
    if (w) occupied.add(w.id)
    if (c.harness === "chief") continue
    const item: ChatItem = {
      id: "chat-" + c.id,
      chat: c.id,
      space: w?.id,
      host: c.machine,
      preview: c.preview,
      updated: c.updated_ms,
      project: c.project,
      title: c.title || w?.name || c.harness || "Chat",
      working: c.state === "working",
      unread: c.unread,
      active: !!w
    }
    const path = c.cwd || ""
    if (!path || /\/agent-home\/|\/new-chat-\d+$/.test(path)) {
      recent.push(item)
      continue
    }
    const key = (c.machine || "") + "|" + path
    const name = path.split("/").filter(Boolean).pop() || c.project || path
    item.project = name
    let group = folders.get(key)
    if (!group) {
      group = { key, path, name, host: c.machine, items: [], pinned: name === pinnedProject }
      folders.set(key, group)
    }
    if (c.pinned || w?.pinned) group.pinned = true
    group.items.push(item)
  }
  const hasChats = recent.length > 0 || folders.size > 0
  for (const { path, id } of added) {
    const key = "|" + path
    if (!ws.has(id) || occupied.has(id) || folders.has(key)) continue
    folders.set(key, {
      key,
      path,
      name: path.split("/").filter(Boolean).pop() || path,
      items: [],
      space: id,
      pinned: false
    })
  }
  const workspaces = all.filter((w) => w.extra?.kind !== "home")
  for (const items of [recent, ...Array.from(folders.values(), (g) => g.items)]) {
    items.sort((a, b) => Number(b.active) - Number(a.active))
  }
  return { workspaces, folders, recent, hasChats }
}
