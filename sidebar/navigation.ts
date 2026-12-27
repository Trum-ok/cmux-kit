interface Focus {
  id?: string
  space: string | null
  chat: string | null
  details: { id: string; title: string; cwd: string } | null
  workspaces?: string[]
}

interface WindowFocus extends Focus {
  id: string
  workspaces: string[]
}

interface Target {
  space?: string
  chat?: string
  host?: string
}

interface Pending {
  space?: string
  chat?: string | null
  window?: string
}

const [globalFocus, setGlobalFocus] = signal<Focus | null>(null)
const [windows, setWindows] = signal<WindowFocus[]>([])
const claimed = new Set<string>()
const requests = new Map<string, Target & { window: string; at: number }>()

// cmux mounts a separate sidebar for each window, in creation order.
// Keep the binding across extension reloads and changes in keyboard focus.
function sidebarFocus(ctx: SidebarContext) {
  const [id, bind] = ctx.keep<string | null>("windowId", null)
  effect(() => {
    const list = windows()
    if (!list.length) return
    const match = list.find((w) => w.id === id()) || list.find((w) => !claimed.has(w.id))
    if (match) {
      claimed.add(match.id)
      if (match.id !== id()) bind(match.id)
    }
  })
  return computed(() => windows().find((w) => w.id === id()) || globalFocus())
}

const navigationTimeout = 5000
const monitorTimeout = 16000
let lastReport = 0

// Only a window report from the monitor can collect clicks. Plain meter
// samples are also accepted from the CLI and must leave the queue intact.
function reply(list: WindowFocus[]) {
  lastReport = Date.now()
  const queue = Array.from(requests.values()).filter(
    (r) => lastReport - r.at < navigationTimeout && list.some((w) => w.id === r.window)
  )
  requests.clear()
  return queue.length ? { ok: true, navigation: JSON.stringify(queue) } : { ok: true }
}

function createNavigation(windowFocus: ReadValue<Focus | null>, spaces: Watch<Workspace>) {
  const [pending, setPending] = signal<Pending | null>(null)
  let navigation = 0
  effect(() => {
    const target = pending()
    const actual = windowFocus()
    if (!target || !actual || target.window !== actual.id) return
    if (target.chat ? target.chat !== actual.chat : target.space !== actual.space) return
    if (target.window) requests.delete(target.window)
    setPending(null)
  })
  const selection = computed(() => pending() || windowFocus())
  function openTarget(r: Target) {
    if (r.chat) {
      return cmux.actions.run("agent.openSessionTab", {
        session: r.chat,
        ...(r.host ? { host: r.host } : {})
      })
    }
    const workspace = spaces.value()?.find((w) => w.id === r.space)
    if (!workspace) throw new Error("This workspace has already closed")
    return cmux.actions.run("goToWorkspace", { workspace: workspace.extra?.key || workspace.id })
  }
  async function activate(r: Target) {
    const request = ++navigation
    const before = windowFocus()
    try {
      // Even a single window may list workspaces from a closed window.
      // Use the monitor to attach them before selecting them.
      if (windows().length) {
        const windowId = before?.id
        if (!windowId) throw Error("Waiting for the window list")
        if (Date.now() - lastReport >= monitorTimeout)
          throw Error("The sidebar monitor is offline. Check the monitor and try again.")
        if (!pending() && (r.chat ? r.chat === before.chat : r.space === before.space)) return
        requests.set(windowId, {
          window: windowId,
          space: r.space,
          chat: r.chat,
          host: r.host,
          at: Date.now()
        })
        setPending({ space: r.space, chat: r.chat, window: windowId })
        cmux.timer.after(navigationTimeout, () => {
          if (request !== navigation || !pending()) return
          requests.delete(windowId)
          setPending(null)
          cmux.toast({
            title: "Could not open the selection",
            message: "Check the sidebar monitor.",
            tone: "warning"
          })
        })
        return
      }
      // cmux preserves the user gesture only until the first await.
      const opening = openTarget(r)
      const chat = r.chat || (before?.space === r.space ? before?.chat : null)
      if (!pending() && before?.space === r.space && chat === before?.chat) {
        await opening
        return
      }
      setPending({ space: r.space, chat })
      cmux.timer.after(800, () => {
        if (request === navigation && pending()) setPending(null)
      })
      await opening
    } catch (e) {
      if (request !== navigation) return
      setPending(null)
      cmux.toast({
        title: r.chat ? "Could not open the chat" : "Could not switch workspaces",
        message: errorMessage(e),
        tone: "warning"
      })
    }
  }
  return { selection, activate }
}
