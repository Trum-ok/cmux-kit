interface Usage {
  cpu: number
  ram: number
}

interface MonitorSample extends Usage {
  at: number
  history: Usage[]
}

// Keep the tuple in sync with publish() in monitor/monitor.swift.
type MonitorReport = [
  reading: string | null,
  space: string | null,
  chat: string | null,
  repos: Record<string, string> | null,
  details: WindowFocus["details"],
  windows: WindowFocus[]
]

const chartIntervals = 12
const [sample, update] = signal<MonitorSample | null>(null)

function parseUsage(usage: string): Usage {
  const values = usage.split(",")
  const [cpu, ram] = values.map(Number)
  if (values.length !== 2 || values.some((v) => !v.trim()) ||
      ![cpu, ram].every((v) => Number.isFinite(v) && v >= 0 && v <= 100))
    throw Error("Invalid usage")
  return { cpu, ram }
}

function report({ usage }: { usage: string }) {
  let source: WindowFocus[] | undefined
  let meters: Usage | undefined
  if (usage.startsWith("[")) {
    const [reading, space, chat, repos, details, list]: MonitorReport = JSON.parse(usage)
    if (reading !== null) meters = parseUsage(reading)
    if (list) {
      source = list
      for (const id of claimed) if (!list.some((w) => w.id === id)) claimed.delete(id)
      const next = list.map((w) => {
        const old = windows().find((o) => o.id === w.id)
        return old &&
          old.space === w.space &&
          old.chat === w.chat &&
          old.details?.title === w.details?.title &&
          old.details?.cwd === w.details?.cwd &&
          old.workspaces?.length === w.workspaces?.length &&
          (!w.workspaces || w.workspaces.every((id, i) => old.workspaces[i] === id))
          ? old
          : w
      })
      if (next.length !== windows().length || next.some((w, i) => w !== windows()[i])) setWindows(next)
    }
    if (repos) setRepositories(repos)
    const prev = globalFocus()
    if (
      prev?.space !== space ||
      prev?.chat !== chat ||
      prev?.details?.title !== details?.title ||
      prev?.details?.cwd !== details?.cwd
    )
      setGlobalFocus({ space, chat, details })
    if (reading === null) return source ? reply(source) : { ok: true }
  }
  const { cpu, ram } = meters ?? parseUsage(usage)
  const at = Date.now()
  const previous = sample()
  const history = previous && at - previous.at < 11000 ? previous.history.slice(-chartIntervals) : []
  history.push({ cpu, ram })
  update({ cpu, ram, at, history })
  return source ? reply(source) : { ok: true }
}
function renderSection() {
  cmux.timer.every(5000, () => {
    const last = sample()
    if (last && Date.now() - last.at >= monitorTimeout) update(null)
  })
  function chart(key: keyof Usage) {
    const motion = { duration: 0.7, curve: "easeInOut" } as const
    const step = 150 / chartIntervals
    const tone = cmux.theme.accent
    const points = computed(() => {
      const values = (sample()?.history || []).map((row) => row[key])
      const lo = Math.min(...values),
        hi = Math.max(...values)
      const scale = Math.max(key === "cpu" ? 35 : 12, hi - lo)
      // Connect the actual samples directly, one native segment per interval.
      return values.map((v) => (7 * (lo + hi - 2 * v)) / scale)
    })
    const parts = [
      Rectangle().frame({ maxWidth: "infinity", height: 1 }).fill(cmux.theme.separator).opacity(0.35)
    ]
    for (let i = 0; i < chartIntervals; i++) {
      const end = () => points().length - chartIntervals + i
      const dy = () => (end() > 0 ? points()[end()] - points()[end() - 1] : 0)
      parts.push(
        ZStack([
          Capsule()
            .fill(tone)
            .frame(() => ({ width: Math.hypot(step, dy()) + 1.35, height: 1.5 }))
            .rotation(() => (Math.atan2(dy(), step) * 180) / Math.PI)
            .animation(motion)
        ])
          .position({ unit: "fraction", x: (i + 0.5) / chartIntervals, y: 0.5 })
          .offset(() => ({ y: end() > 0 ? points()[end()] - dy() / 2 : 0 }))
          .opacity(() => (end() > 0 ? 1 : 0))
          .animation(motion)
      )
    }
    parts.push(
      Circle()
        .fill(tone)
        .frame({ width: 4, height: 4 })
        .position({ unit: "fraction", x: 1, y: 0.5 })
        .offset(() => ({ y: points()[points().length - 1] || 0 }))
        .opacity(() => (sample() ? 1 : 0))
        .animation(motion)
    )
    return ZStack(parts).frame({ minWidth: 0, maxWidth: "infinity", height: 18 })
  }
  function meter(label: string, key: keyof Usage) {
    const percentage = () => {
      const current = sample()
      return current ? current[key] + "%" : "—"
    }
    return ZStack([
      chart(key).paddingHorizontal(39).offset({ x: -4 }),
      HStack({ spacing: 0 }, [
        Text(label)
          .font("caption")
          .monospaced()
          .color("secondary")
          .lineLimit(1)
          .frame({ width: 28, alignment: "leading" }),
        Rectangle().frame({ minWidth: 0, maxWidth: "infinity", height: 1 }).opacity(0),
        Text(percentage).font("caption").monospaced().lineLimit(1).frame({ width: 36, alignment: "trailing" })
      ]).frame({ maxWidth: "infinity", height: 18 })
    ]).frame({ maxWidth: "infinity", height: 18 })
  }
  const meters = ZStack([
    Rectangle().fill("#00000069").frame({ height: 64 }).cornerRadius(7),
    VStack({ spacing: 4 }, [meter("CPU", "cpu"), meter("RAM", "ram")])
      .padding(8)
      .background(cmux.theme.hover)
      .cornerRadius(16),
    textShield(56)
  ])
    .frame({ height: 56 })
    .clipped(false)
  return VStack({ spacing: 4 }, [winterRow(), meters])
}
globalThis.__cmuxAppExports = { renderSection, report, renderProjects, projectCard }
