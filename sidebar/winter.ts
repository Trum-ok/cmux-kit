function newYear(at: number) {
  const date = new Date(at)
  const today = date.getMonth() === 0 && date.getDate() === 1
  return date.getFullYear() + (today ? 0 : 1)
}

function winterRow() {
  const [mode, change] = signal(0)
  const [now, tick] = signal(Date.now())
  cmux.timer.every(15000, () => tick(Date.now()))
  const countdown = () => {
    const minutes = Math.ceil((new Date(newYear(now()), 0, 1).getTime() - now()) / 60000)
    if (minutes <= 0) return "Happy New Year!"
    const pad = (n: number) => String(n).padStart(2, "0")
    return Math.floor(minutes / 1440) + "d " + pad(Math.floor(minutes / 60) % 24) + ":" + pad(minutes % 60)
  }
  const rows = [
    "*",
    "***",
    "*",
    "h",
    "hgg",
    "hhogg",
    "hgggggd",
    "ddggd",
    "hhggggd",
    "hggggoogg",
    "hhoogggggdd",
    "ddgggdddd",
    "hhgggggoogg",
    "hgggoogggggdd",
    "hhgggggggggoogg",
    "ddgggddddgggddd",
    "btt",
    "btt"
  ]
  const colors: Record<string, string> = {
    "*": "#F2CC60",
    h: "#70D995",
    g: "#2EAF61",
    d: "#187147",
    b: "#CD905B",
    t: "#94552D"
  }
  const tree = rows.map((row) =>
    HStack({ spacing: 0 }, [
      Spacer(),
      ...(row.match(/(.)\1*/g) ?? []).map((run) => {
        const c = run[0]
        const shade = c === "o" ? () => ["#FF474D", "#F2CC60", colors.g][mode()] : colors[c]
        return Rectangle()
          .frame({ width: run.length * 2, height: 2 })
          .fill(shade)
      }),
      Spacer()
    ]).frame({ height: 2 })
  )
  const content = HStack({ spacing: 8 }, [
    VStack({ spacing: 0 }, tree).frame({ width: 32, height: 36 }),
    Text(() => String(newYear(now()))).font("caption").monospaced().color("secondary").lineLimit(1),
    Spacer(),
    Text(countdown).font("caption").monospaced().color("primary").lineLimit(1)
  ])
    .paddingHorizontal(8)
    .frame({ maxWidth: "infinity", height: 40 })
  return ZStack([content, textShield(40).onTap(() => change((mode() + 1) % 3))])
}
