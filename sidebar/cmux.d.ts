// The subset of cmux globals consumed by this extension.
type ReadValue<T> = () => T
type Binding<T> = T | ReadValue<T>
type Signal<T> = [ReadValue<T>, (value: T) => void]
declare function signal<T>(initial: T): Signal<T>
declare function computed<T>(read: ReadValue<T>): ReadValue<T>
declare function effect(run: () => void): void

interface SidebarContext {
  keep<T>(key: string, initial: T): Signal<T>
}

interface Workspace {
  id: string
  name: string
  pinned?: boolean
  extra?: { key?: string; kind?: string; name_source?: string }
}

interface Chat {
  id: string
  title?: string
  cwd?: string
  workspace?: string | null
  harness?: string
  machine?: string
  project?: string
  preview?: string
  updated_ms?: number
  state?: string
  unread?: boolean
  pinned?: boolean
}

interface Watch<T> {
  value(): T[] | null
  status(): string
}

declare const cmux: {
  watch(name: "workspace.list"): Watch<Workspace>
  watch(name: "chat.list"): Watch<Chat>
  actions: {
    run(name: "openFolder", args: Record<string, never>): Promise<unknown>
    run(name: "goToWorkspace", args: { workspace: string }): Promise<unknown>
    run(name: "agent.openSessionTab", args: { session: string; host?: string }): Promise<unknown>
  }
  terminal: { list(args: { workspace: string }): Promise<{ cwd?: string }[]> }
  timer: {
    after(ms: number, run: () => void): void
    every(ms: number, run: () => void): void
  }
  toast(options: { title: string; message: string; tone: "warning" }): void
  theme: { accent: string; separator: string; hover: string }
}

interface Frame {
  width?: number
  minWidth?: number
  maxWidth?: number | "infinity"
  height?: number
  alignment?: "leading" | "trailing"
}

interface View {
  frame(size: Binding<Frame>): this
  padding(insets: Binding<number | { leading?: number; trailing?: number }>): this
  paddingHorizontal(amount: number): this
  font(font: string | number): this
  weight(weight: string): this
  monospaced(): this
  lineLimit(lines: number): this
  truncation(mode: string): this
  color(color: string): this
  fill(color: Binding<string>): this
  background(color: string): this
  opacity(value: Binding<number>): this
  cornerRadius(radius: number): this
  clipped(value: boolean): this
  stroke(color: string): this
  strokeWidth(width: number): this
  layoutPriority(priority: number): this
  position(point: { unit: "fraction"; x: number; y: number }): this
  offset(point: Binding<{ x?: number; y?: number }>): this
  rotation(degrees: Binding<number>): this
  animation(options: { duration: number; curve: string }): this
  loop(options: Binding<{ effect: string; period: number } | null>): this
  onTap(action: () => void): this
  help(text: Binding<string>): this
  contextMenu(items: () => View[]): this
}

type Child = Binding<View | null>
declare function HStack(layout: { spacing: number }, children: Child[]): View
declare function VStack(layout: { spacing: number }, children: Child[]): View
declare function ZStack(children: Child[]): View
declare function ForEach<T>(
  options: { items: ReadValue<T[]>; key: (item: T) => string; spacing: number },
  render: (item: ReadValue<T>) => View
): View
declare function Button(label: string | View, action: () => void): View
declare function Row(options: {
  title: Binding<string>
  symbol?: Binding<string | null>
  selected?: Binding<boolean>
}): View
declare function Text(label: Binding<string>): View
declare function Icon(name: Binding<string>): View
declare function RoundedRectangle(options: { cornerRadius: number }): View
declare function Rectangle(): View
declare function Circle(): View
declare function Capsule(): View
declare function Spacer(): View
declare function ProgressView(): View

declare var __cmuxAppExports: {
  renderSection: typeof renderSection
  report: typeof report
  renderProjects: typeof renderProjects
  projectCard: typeof projectCard
}
