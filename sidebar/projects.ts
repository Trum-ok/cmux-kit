interface WorkspaceRow {
  kind: "workspace"
  id: string
  space: string
  shortcut: string
  title: string
  auto: boolean
}

interface FolderRow {
  kind: "folder"
  id: string
  key: string
  path: string
  title: string
  space?: string
  host?: string
  pinned: boolean
  count: number
  limit: number
}

type Section = "Workspaces" | "Projects" | "Recents"
type SidebarRow =
  | WorkspaceRow
  | FolderRow
  | (ChatItem & { kind: "chat"; indent: boolean })
  | { kind: "section"; id: string; title: Section }
  | { kind: "more"; id: string; key: string; limit: number; indent: boolean }
  | { kind: "gap"; id: string }

type ProjectArgs = { key?: string; action?: string }

// AppKit tests overlapping rows in their former order after a move. Rebuild
// both sides of each crossing, but keep rows that only shifted after an insert
// or removal. Each mount owns just its last visible set of positions.
function createRowKeys() {
  let previous: (SidebarRow & { renderKey: string })[] = []
  let serial = 0
  // A chat moving between Projects and Recents needs new static indentation.
  const indent = (r: SidebarRow) => "indent" in r && r.indent
  return (rows: SidebarRow[]) => {
    // Most changes just update focus, labels or badges.
    if (rows.length === previous.length && rows.every((r, i) =>
      r.id === previous[i].id && indent(r) === indent(previous[i])
    )) return rows.map((r, i) => Object.assign(r, { renderKey: previous[i].renderKey }))

    const positions = new Map<string, number>()
    previous.forEach((r, i) => positions.set(r.id, i))
    // A crossing has a larger old index to its left or a smaller one to its
    // right. Scan from both ends so a large move remains linear.
    const crossed = new Set<number>()
    let largest = -1
    for (let i = 0; i < rows.length; i++) {
      const index = positions.get(rows[i].id)
      if (index === undefined) continue
      if (index < largest) crossed.add(i)
      else largest = index
    }
    let smallest = previous.length
    for (let i = rows.length - 1; i >= 0; i--) {
      const index = positions.get(rows[i].id)
      if (index === undefined) continue
      if (index > smallest) crossed.add(i)
      else smallest = index
    }
    previous = rows.map((row, i) => {
      const index = positions.get(row.id)
      const renderKey = index !== undefined && !crossed.has(i) && indent(previous[index]) === indent(row)
        ? previous[index].renderKey : String(++serial)
      return Object.assign(row, { renderKey })
    })
    return previous
  }
}

function isRow<K extends SidebarRow["kind"]>(
  item: ReadValue<SidebarRow>,
  kind: K
): item is ReadValue<Extract<SidebarRow, { kind: K }>> {
  return item().kind === kind
}

function errorMessage(error: unknown) {
  return String(error instanceof Error ? error.message : error)
}

const pinnedProject: string | null = /* local pin */ null
// With workspacesOnly, Command-1 starts at the first non-Home workspace
// in this window. Other workspaces are still available by clicking.
function workspaceRows(workspaces: Workspace[], order?: string[]) {
  const remaining = new Map(workspaces.map((w) => [w.id, w]))
  const rows: WorkspaceRow[] = []
  function add(w: Workspace, shortcut: string) {
    rows.push({
      id: "space-" + w.id,
      kind: "workspace",
      space: w.id,
      shortcut,
      title: w.name,
      auto: w.extra?.name_source === "auto"
    })
  }
  for (const id of order || []) {
    const w = remaining.get(id)
    if (!w) continue
    remaining.delete(id)
    add(w, rows.length < 9 ? String(rows.length + 1) : "")
  }
  for (const w of remaining.values()) add(w, "")
  return rows
}

function chatPreview(r: ChatItem, now: number) {
  const minutes = Math.max(0, Math.floor((now - (r.updated ?? 0)) / 60000))
  const age = !r.updated
    ? ""
    : minutes < 1
      ? "now"
      : minutes < 60
        ? minutes + "m"
        : minutes < 1440
          ? Math.floor(minutes / 60) + "h"
          : Math.floor(minutes / 1440) + "d"
  const title = r.title.trim()
  const snippet = (r.preview || "").replace(/\s+/g, " ").trim()
  const heading = age ? title + "   ·   " + age : title
  const location = [r.project, r.host || "Local"].filter(Boolean).join("   ·   ")
  return [heading, snippet !== title ? snippet : "", location].filter(Boolean).join("\n\n")
}
const [repositories, setRepositories] = signal<Record<string, string>>({})

// Keep pointer drags on the row instead of the selectable Text underneath.
function textShield(height: number) {
  return Rectangle().fill("clear").frame({ maxWidth: "infinity", height })
}

function renderProjects(ctx: SidebarContext) {
  const windowFocus = sidebarFocus(ctx)
  const [now, tick] = signal(Date.now())
  cmux.timer.every(60000, () => tick(Date.now()))
  const chats = cmux.watch("chat.list")
  const spaces = cmux.watch("workspace.list")
  const [collapsed, fold] = signal<Partial<Record<Section, boolean>>>({})
  const { selection, activate } = createNavigation(windowFocus, spaces)
  // Only supplement chat.list when the focused session is missing.
  const fallback = computed(() => {
    const focus = windowFocus()
    if (!focus?.details || chats.value()?.some((c) => c.id === focus.chat)) return null
    return { ...focus.details, workspace: focus.space }
  })
  const focusedChat = computed(() => {
    const id = selection()?.chat
    return id ? (chats.value() || []).find((c) => c.id === id) || fallback() : null
  })
  const added = watchNewFolders(spaces)
  async function chooseProject() {
    try {
      await cmux.actions.run("openFolder", {})
    } catch (e) {
      cmux.toast({
        title: "Could not open the folder picker",
        message: "Check actions:run in Settings → Apps → Mac Monitor. " + errorMessage(e),
        tone: "warning"
      })
    }
  }
  const grouped = computed(() =>
    groupProjects(spaces.value() || [], chats.value() || [], fallback(), added(), pinnedProject)
  )
  effect(() => indexProjects(windowFocus()?.id, grouped().folders))
  const keyRows = createRowKeys()
  const model = computed(() => {
    const { workspaces, folders, recent } = grouped()
    const out: SidebarRow[] = []
    const chat = selection()?.chat
    header("Workspaces")
    if (!collapsed().Workspaces) out.push(...workspaceRows(workspaces, windowFocus()?.workspaces))
    function header(title: Section) {
      out.push({ id: title, title, kind: "section" })
    }
    function add(items: ChatItem[], key: string, indent: boolean) {
      const limit = limits()[key] ?? 5
      if (!limit) return
      // Keep the usual rows in place and reveal only the focused chat beyond the limit.
      const visible = items.slice(0, limit)
      const extra = chat && items.find((r, i) => i >= limit && r.chat === chat)
      if (extra) visible.push(extra)
      for (const entry of visible) out.push({ ...entry, kind: "chat", indent })
      if (items.length > visible.length) out.push({ id: "more-" + key, kind: "more", key, limit, indent })
    }
    header("Projects")
    let firstProject = true
    if (!collapsed().Projects)
      for (const pinned of [true, false]) {
        for (const group of folders.values()) {
          const { key, name, items } = group
          if ((pins()[key] ?? group.pinned) !== pinned) continue
          if (!firstProject) out.push({ id: "gap-" + key, kind: "gap" })
          firstProject = false
          out.push({
            id: (group.space ? "new-" + group.space : "folder-") + key,
            key,
            pinned,
            space: group.space,
            kind: "folder",
            title: cardFolders().get(key)?.name ?? name,
            path: group.path,
            host: group.host,
            count: items.length,
            limit: limits()[key] ?? 5
          })
          add(items, key, true)
        }
      }
    header("Recents")
    if (!collapsed().Recents) add(recent, "recent", false)
    return keyRows(out)
  })
  // Let the host animate one label per working chat, with no JS frame timers.
  const shimmer = { effect: "shimmer", period: 2 }
  function chatTitle(item: ReadValue<ChatItem>, indent: string) {
    return HStack({ spacing: 0 }, [
      Text(() => indent + item().title)
        .font("body")
        .lineLimit(1)
        .truncation("tail")
        .loop(() => (item().working ? shimmer : null)),
      Spacer()
    ])
      .frame({ minWidth: 0, maxWidth: "infinity", alignment: "leading" })
      .padding(() => ({ leading: 8, trailing: item().unread ? 24 : 8 }))
  }
  // Nesting the element at (0, 0) keeps cmux from applying the row offset twice during hit testing.
  const hitRow = (view: View) => VStack({ spacing: 0 }, [view])
  return VStack({ spacing: 0 }, [
    () =>
      grouped().hasChats
        ? null
        : chats.status() === "loading"
          ? ProgressView()
          : ZStack([
              Text(() => (chats.status() === "error" ? "Chats unavailable" : "No chats")).color("secondary"),
              textShield(18)
            ]),
    ForEach({ items: model, key: (r) => r.renderKey, spacing: 0 }, (item: ReadValue<SidebarRow>) => {
      if (item().kind === "gap") return Spacer().frame({ height: 4 })
      if (isRow(item, "section")) {
        const r = item()
        const closed = () => !!collapsed()[r.title]
        const toggle = () => fold({ ...collapsed(), [r.title]: !closed() })
        const top = r.title === "Workspaces" ? 0 : 20
        const bar = HStack({ spacing: 0 }, [
          ZStack([
            HStack({ spacing: 0 }, [
              Text(r.title).font("caption").weight("semibold").color("secondary").lineLimit(1),
              Spacer()
            ]),
            textShield(24).onTap(toggle)
          ]),
          r.title === "Projects"
            ? Button(Icon("plus").font("body").frame({ width: 24, height: 24 }), chooseProject)
            : null,
          Icon(() => (closed() ? "chevron.right" : "chevron.down"))
            .font("caption")
            .color("secondary")
            .frame({ width: 24, height: 24 })
            .onTap(toggle)
        ])
          .frame({ maxWidth: "infinity", height: 24 })
          .paddingHorizontal(8)
        return VStack({ spacing: 0 }, [
          top ? Spacer().frame({ height: top }) : null,
          bar,
          Spacer().frame({ height: 5 })
        ]).frame({ maxWidth: "infinity", height: top + 29 })
      }
      const rowData = item()
      const indent = "indent" in rowData && rowData.indent ? "\u200b\u2003\u2060\u2003\u2060\u2003" : ""
      if (isRow(item, "more"))
        return hitRow(
          Row({ title: indent + "Show more", symbol: item().indent ? null : "ellipsis" })
            .opacity(0.58)
            .onTap(() => resize({ ...limits(), [item().key]: item().limit + 5 }))
        )
      if (isRow(item, "folder")) {
        const r = item()
        const show = (n: number) => resize({ ...limits(), [r.key]: n })
        const toggle = () => (item().space ? activate(item()) : show(item().limit ? 0 : 5))
        return hitRow(
          Row({
            title: () => item().title,
            symbol: () => (!item().space && item().limit ? "folder.fill" : "folder")
          })
            .onTap(toggle)
            .contextMenu(() => [
              Button(item().pinned ? "Unpin" : "Pin", () => pin({ ...pins(), [r.key]: !item().pinned })),
              ...(item().count > 5
                ? [
                    Button(item().limit >= item().count ? "Show first 5 chats" : "Show all chats", () =>
                      show(item().limit >= item().count ? 5 : item().count)
                    )
                  ]
                : [])
            ])
        )
      }
      if (isRow(item, "workspace"))
        return hitRow(
          ZStack([
            Row({ title: " ", selected: () => selection()?.space === item().space }),
            HStack({ spacing: 6 }, [
              Text(() =>
                item().auto && selection()?.space === item().space
                  ? focusedChat()?.title || item().title
                  : item().title
              )
                .font("body")
                .lineLimit(1)
                .truncation("tail"),
              Spacer(),
              () =>
                item().shortcut
                  ? ZStack([
                      RoundedRectangle({ cornerRadius: 3 })
                        .stroke("#9198A1")
                        .strokeWidth(1)
                        .frame({ width: 16, height: 16 })
                        .opacity(0.36),
                      Text(() => item().shortcut)
                        .font(10)
                        .weight("medium")
                        .monospaced()
                        .color("#9198A1")
                    ])
                      .frame({ width: 16, height: 16 })
                      .layoutPriority(1)
                  : null
            ])
              .frame({ maxWidth: "infinity", alignment: "leading" })
              .paddingHorizontal(8),
            textShield(26).onTap(() => activate(item()))
          ])
        )
      if (!isRow(item, "chat")) throw Error("Unknown sidebar row")
      const selected = () => selection()?.chat === item().chat
      const row = Row({ title: " ", symbol: null, selected })
      return hitRow(
        ZStack([
          row.padding(() => ({ trailing: item().unread ? 16 : 0 })),
          chatTitle(item, indent),
          Circle()
            .fill("#388BFD")
            .frame({ width: 8, height: 8 })
            .position({ unit: "fraction", x: 0.94, y: 0.5 })
            .opacity(() => (item().unread ? 1 : 0)),
          textShield(26).onTap(() => activate(item()))
        ])
          .help(() => chatPreview(item(), now()))
      )
    })
  ])
}
