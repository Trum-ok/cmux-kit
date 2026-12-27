// The card command has no view context. Keep project preferences shared and
// publish only folder metadata, never references to mounted views or chats.
const [pins, pin] = signal<Record<string, boolean>>({})
const [limits, resize] = signal<Record<string, number>>({})
type CardFolder = Pick<Project, "key" | "name" | "host" | "path" | "pinned"> & { count: number }
const foldersByWindow = new Map<string, CardFolder[]>()
const [cardFolders, setCardFolders] = signal(new Map<string, CardFolder>())

function indexProjects(windowId: string | undefined, folders: Map<string, Project>) {
  const live = new Set(windows().map((w) => w.id))
  const id = windowId ?? ""
  let removed = false
  for (const other of foldersByWindow.keys()) {
    if (other !== id && !live.has(other)) {
      foldersByWindow.delete(other)
      removed = true
    }
  }
  // Working state, unread markers and focus can change without affecting
  // project metadata. Avoid invalidating every mounted sidebar in that case.
  const before = foldersByWindow.get(id)
  const entries = Array.from(folders.values(), ({ key, name, host, path, pinned, items }) =>
    ({ key, name, host, path, pinned, count: items.length })
  )
  if (!removed && before?.length === entries.length && entries.every((entry, i) => {
    const old = before[i]
    return old.key === entry.key && old.name === entry.name && old.host === entry.host &&
      old.path === entry.path && old.pinned === entry.pinned && old.count === entry.count
  })) return
  foldersByWindow.set(id, entries)

  const cards = new Map<string, CardFolder>()
  for (const group of foldersByWindow.values()) {
    for (const folder of group) {
      const previous = cards.get(folder.key)
      if (!previous || previous.count < folder.count) cards.set(folder.key, folder)
    }
  }
  // The native preview matches the accessibility label, even when only one
  // of several identically named folders is visible in the scroll area.
  const names = new Set<string>(), duplicates = new Set<string>()
  for (const { name } of cards.values()) {
    if (names.has(name)) duplicates.add(name)
    names.add(name)
  }
  const repeated = Array.from(cards.values()).filter((r) => duplicates.has(r.name))
  for (const folder of repeated.sort((a, b) => a.key.localeCompare(b.key))) {
    const parent = folder.path.split("/").filter(Boolean).slice(-2, -1)[0] ?? "/"
    const label = folder.name + " · " + (folder.host ? folder.host + ":" : "") + parent
    let name = label
    for (let n = 2; names.has(name); n++) name = label + " (" + n + ")"
    names.add(name)
    cards.set(folder.key, { ...folder, name })
  }
  setCardFolders(cards)
}

function projectCard({ key, action }: ProjectArgs) {
  const cards = cardFolders()
  if (action && action !== "show" && action !== "hide") {
    const folder = key && cards.get(key)
    if (!folder) throw Error("Project unavailable")
    if (action === "pin" || action === "unpin") pin({ ...pins(), [folder.key]: action === "pin" })
    else if (action === "all" || action === "five")
      resize({ ...limits(), [folder.key]: action === "all" ? folder.count : 5 })
  }
  const projects = Array.from(cards.values(), ({ key, name, count, pinned, host, path }) => ({
    key, name, count,
    pinned: pins()[key] ?? pinned,
    limit: limits()[key] ?? 5,
    path: host ? host + ":" + path : path,
    repo: host ? "" : repositories()[path] || ""
  }))
  projects.sort((a, b) => Number(b.pinned) - Number(a.pinned))
  return { projects: JSON.stringify(projects) }
}
