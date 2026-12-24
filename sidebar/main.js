const [globalFocus,setGlobalFocus]=signal(null)
const [windows,setWindows]=signal([])
const claimed=new Set()
const requests=new Map()

// cmux mounts a separate sidebar for each window, in creation order.
// Keep the binding across extension reloads and changes in keyboard focus.
function sidebarFocus(ctx){
  const [id,bind]=ctx.keep("windowId",null)
  effect(()=>{
    const list=windows()
    if(!list.length)return
    const match=list.find(w=>w.id===id())||list.find(w=>!claimed.has(w.id))
    if(match){
      claimed.add(match.id)
      if(match.id!==id())bind(match.id)
    }
  })
  return computed(()=>windows().find(w=>w.id===id())||globalFocus())
}

// With workspacesOnly, Command-1 starts at the first non-Home workspace
// in this window. Other workspaces are still available by clicking.
function workspaceRows(workspaces,order){
  const remaining=new Map(workspaces.map(w=>[w.id,w]))
  const rows=[]
  function add(w,shortcut){
    rows.push({id:"space-"+w.id,workspace:true,space:w.id,shortcut,title:w.name,auto:w.extra?.name_source==="auto"})
  }
  for(const id of order||[]){
    const w=remaining.get(id)
    if(!w)continue
    remaining.delete(id)
    add(w,rows.length<9?String(rows.length+1):"")
  }
  for(const w of remaining.values())add(w,"")
  return rows
}

function reply(){
  const queue=Array.from(requests.values()).filter(r=>Date.now()-r.at<2000)
  requests.clear()
  return queue.length?{ok:true,navigation:JSON.stringify(queue)}:{ok:true}
}
function chatPreview(r,now){
  const minutes=Math.max(0,Math.floor((now-r.updated)/60000))
  const age=!r.updated?"":minutes<1?"now":minutes<60?minutes+"m":
    minutes<1440?Math.floor(minutes/60)+"h":Math.floor(minutes/1440)+"d"
  const title=r.title.trim()
  const snippet=(r.preview||"").replace(/\s+/g," ").trim()
  const heading=age?title+"   ·   "+age:title
  const location=[r.project,r.host||"Local"].filter(Boolean).join("   ·   ")
  return [heading,snippet!==title?snippet:"",location].filter(Boolean).join("\n\n")
}
const [repositories,setRepositories]=signal({})
function projectPreview(r){
  const path=r.host?r.host+":"+r.path:r.path.replace(/^\/Users\/[^/]+(?=\/|$)/,"~")
  const repo=!r.host&&repositories()[r.path]
  const count=r.count+" "+(r.count===1?"chat":"chats")
  return [r.title+(r.pinned?"   ·   Pinned":""),count,"",...(repo?[repo]:[]),path].join("\n")
}
let accessProjects
function projectCard(args){
  if(!accessProjects)throw Error("Sidebar unavailable")
  return accessProjects(args)
}
function renderProjects(ctx){
  const windowFocus=sidebarFocus(ctx)
  const [now,tick]=signal(Date.now())
  cmux.timer.every(60000,()=>tick(Date.now()))
  const chats=cmux.watch("chat.list")
  const spaces=cmux.watch("workspace.list")
  const [limits,resize]=signal({})
  const [collapsed,fold]=signal({})
  const [pending,setPending]=signal(null)
  let navigation=0
  effect(()=>{
    const target=pending()
    const actual=windowFocus()
    if(!target||!actual||actual===target.before)return
    setPending(null)
  })
  // Only supplement chat.list when the focused session is missing.
  const fallback=computed(()=>{
    const focus=windowFocus()
    if(!focus?.details||chats.value()?.some(c=>c.id===focus.chat))return null
    return {...focus.details,workspace:focus.space}
  })
  const selection=computed(()=>pending()||windowFocus())
  const focusedChat=computed(()=>{
    const id=selection()?.chat
    return id?((chats.value()||[]).find(c=>c.id===id)||fallback()):null
  })
  function openTarget(r){
    if(r.chat){
      return cmux.actions.run("agent.openSessionTab",{session:r.chat,...(r.host?{host:r.host}:{})})
    }
    const workspace=spaces.value()?.find(w=>w.id===r.space)
    if(!workspace)throw new Error("This workspace has already closed")
    return cmux.actions.run("goToWorkspace",{workspace:workspace.extra?.key||workspace.id})
  }
  async function activate(r){
    const request=++navigation
    const before=windowFocus()
    try{
      // Even a single window may list workspaces from a closed window.
      // Use the monitor to attach them before selecting them.
      if(windows().length){
        if(!before?.id)throw Error("Waiting for the window list")
        if(!pending()&&(r.chat?r.chat===before.chat:r.space===before.space))return
        requests.set(before.id,{window:before.id,space:r.space,chat:r.chat,host:r.host,at:Date.now()})
        setPending({space:r.space,chat:r.chat,before})
        cmux.timer.after(5000,()=>{
          if(request!==navigation||!pending())return
          requests.delete(before.id)
          setPending(null)
          cmux.toast({title:"Could not open the selection",message:"Check the sidebar monitor.",tone:"warning"})
        })
        return
      }
      // cmux preserves the user gesture only until the first await.
      const opening=openTarget(r)
      const chat=r.chat||(before?.space===r.space?before.chat:null)
      if(!pending()&&before?.space===r.space&&chat===before?.chat){
        await opening
        return
      }
      setPending({space:r.space,chat,before})
      cmux.timer.after(800,()=>{
        if(request===navigation&&pending())setPending(null)
      })
      await opening
    }catch(e){
      if(request!==navigation)return
      setPending(null)
      cmux.toast({title:r.chat?"Could not open the chat":"Could not switch workspaces",
        message:String(e.message||e),tone:"warning"})
    }
  }
  const [pins,pin]=signal({})
  const [native,setNative]=signal(false)
  let until=0
  accessProjects=({key,action})=>{
    const rows=model().filter(r=>r.folder)
    if(action==="show" || action==="hide"){
      until=action==="show"?Date.now()+12000:0
      setNative(!!until)
      if(until)cmux.timer.after(12500,()=>{if(Date.now()>=until)setNative(false)})
    }else if(action){
      const r=rows.find(r=>r.key===key)
      if(!r)throw Error("Project unavailable")
      if(action==="pin"||action==="unpin")pin({...pins(),[key]:action==="pin"})
      else if(action==="all"||action==="five")resize({...limits(),[key]:action==="all"?r.count:5})
    }
    return {projects:JSON.stringify(model().filter(r=>r.folder).map(r=>({
      key:r.key,name:r.title,count:r.count,pinned:r.pinned,limit:r.limit,
      path:r.host?r.host+":"+r.path:r.path,repo:r.host?"":repositories()[r.path]||""
    })))}
  }
  const [added,setAdded]=signal([])
  async function chooseProject(){
    try{await cmux.actions.run("openFolder",{})}
    catch(e){
      cmux.toast({title:"Could not open the folder picker",message:"Check actions:run in Settings → Apps → Mac Monitor. "+String(e.message||e),tone:"warning"})
    }
  }
  async function readFolder(id,attempt=0){
    try{
      const terminals=await cmux.terminal.list({workspace:id})
      const path=terminals.find(t=>t.cwd)?.cwd
      if(!path && attempt<4){
        cmux.timer.after(500,()=>readFolder(id,attempt+1))
        return
      }
      if(!path)return
      setAdded([...added().filter(x=>x.path!==path),{id,path}])
    }catch(e){cmux.toast({title:"Could not find the project folder",message:String(e.message||e),tone:"warning"})}
  }
  // Folder workspaces may appear after the picker closes, before the first chat.
  let known=null
  effect(()=>{
    const list=spaces.value()
    if(!list)return
    const before=known
    known=new Set(list.map(w=>w.id))
    if(!before)return
    for(const w of list){
      if(!before.has(w.id)&&w.extra?.kind!=="home")readFolder(w.id)
    }
  })
  const grouped=computed(()=>{
    const all=spaces.value()||[]
    const ws=new Map(all.map(w=>[w.id,w]))
    for(const w of all)if(w.extra?.key)ws.set(w.extra.key,w)
    const folders=new Map(), recent=[]
    const list=[...(chats.value()||[])].sort((a,b)=>Number(b.updated_ms||0)-Number(a.updated_ms||0))
    if(fallback())list.unshift(fallback())
    for(const c of list){
      if(c.harness==="chief")continue
      const w=ws.get(c.workspace)
      const item={id:"chat-"+c.id,chat:c.id,space:w?.id,host:c.machine,
        preview:c.preview,updated:c.updated_ms,project:c.project,
        title:c.title||w?.name||c.harness||"Chat",
        working:c.state==="working",unread:c.unread,active:!!w}
      const path=c.cwd||""
      if(!path||/\/agent-home\/|\/new-chat-\d+$/.test(path)){recent.push(item);continue}
      const key=(c.machine||"")+"|"+path
      const name=path.split("/").filter(Boolean).pop()||c.project||path
      item.project=name
      if(!folders.has(key))folders.set(key,{key,path,name,host:c.machine,items:[],pinned:name===null/* local pin */})
      const group=folders.get(key)
      if(c.pinned||w?.pinned) group.pinned=true
      group.items.push(item)
    }
    for(const {path,id} of added()){
      if(!ws.has(id)||list.some(c=>ws.get(c.workspace)?.id===id)||Array.from(folders.values()).some(g=>g.path===path))continue
      const key="|"+path
      folders.set(key,{key,path,name:path.split("/").filter(Boolean).pop()||path,items:[],space:id,pinned:false})
    }
    const workspaces=all.filter(w=>w.extra?.kind!=="home")
    for(const items of [recent,...Array.from(folders.values(),g=>g.items)]){
      items.sort((a,b)=>Number(b.active)-Number(a.active))
    }
    return {workspaces,folders,recent}
  })
  let order="",revision=0
  const model=computed(()=>{
    const {workspaces,folders,recent}=grouped()
    const out=[]
    const chat=selection()?.chat
    header("Workspaces")
    if(!collapsed().Workspaces)out.push(...workspaceRows(workspaces,windowFocus()?.workspaces))
    function header(title){out.push({id:title,title,section:true})}
    function add(items,key,indent){
      const limit=limits()[key]??5
      if(!limit)return
      // Keep the usual rows in place and reveal only the focused chat beyond the limit.
      const visible=items.slice(0,limit)
      const extra=chat&&items.find((r,i)=>i>=limit&&r.chat===chat)
      if(extra)visible.push(extra)
      for(const entry of visible)out.push({...entry,indent})
      if(items.length>visible.length)out.push({id:"more-"+key,more:true,key,limit,indent})
    }
    header("Projects")
    let firstProject=true
    if(!collapsed().Projects)for(const pinned of [true,false]){
      for(const group of folders.values()){
        const {key,name,items}=group
        if((pins()[key]??group.pinned)!==pinned)continue
        if(!firstProject)out.push({id:"gap-"+key,projectGap:true})
        firstProject=false
        out.push({id:(group.space?"new-"+group.space:"folder-")+key,key,pinned,space:group.space,
          folder:true,title:name,path:group.path,host:group.host,count:items.length,limit:limits()[key]??5})
        add(items,key,true)
      }
    }
    header("Recents")
    if(!collapsed().Recents)add(recent,"recent",false)
    // After a reorder, AppKit still tests overlapping regions in their previous order.
    const next=JSON.stringify(out.map(r=>r.id))
    if(order!==next){order=next;revision++}
    return out.map(r=>({...r,renderKey:revision+"-"+r.id}))
  })
  // Let the host animate one label per working chat, with no JS frame timers.
  const shimmer={effect:"shimmer",period:2}
  function chatTitle(item,indent){
    return HStack({spacing:0},[
      Text(()=>indent+item().title).font("body").lineLimit(1).truncation("tail")
        .loop(()=>item().working?shimmer:null),
      Spacer()
    ]).frame({minWidth:0,maxWidth:"infinity",alignment:"leading"})
      .padding(()=>({leading:8,trailing:item().unread?24:8}))
  }
  // Nesting the element at (0, 0) keeps cmux from applying the row offset twice during hit testing.
  const hitRow=view=>VStack({spacing:0},[view])
  return VStack({spacing:0},[
    ()=>model().length?null:chats.status()==="loading"?ProgressView():
      Text(()=>chats.status()==="error"?"Chats unavailable":"No chats").color("secondary"),
    ForEach({items:model,key:r=>r.renderKey,spacing:0},item=>{
      const r=item()
      const show=n=>resize({...limits(),[r.key]:n})
      if(r.projectGap)return Spacer().frame({height:4})
      if(r.section){
        const closed=()=>!!collapsed()[r.title]
        const toggle=()=>fold({...collapsed(),[r.title]:!closed()})
        const top=r.title==="Workspaces"?0:20
        const bar=HStack({spacing:0},[
          HStack({spacing:0},[
            Text(r.title).font("caption").weight("semibold").color("secondary").lineLimit(1),
            Spacer()
          ]).onTap(toggle),
          r.title==="Projects"?Button(Icon("plus").font("body").frame({width:24,height:24}),chooseProject):null,
          Icon(()=>closed()?"chevron.right":"chevron.down").font("caption").color("secondary")
            .frame({width:24,height:24}).onTap(toggle)
        ]).frame({maxWidth:"infinity",height:24}).paddingHorizontal(8)
        return VStack({spacing:0},[
          top?Spacer().frame({height:top}):null,
          bar,
          Spacer().frame({height:5})
        ]).frame({maxWidth:"infinity",height:top+29})
      }
      const indent=r.indent?"\u200b\u2003\u2060\u2003\u2060\u2003":""
      if(r.more)return hitRow(Row({title:indent+"Show more",symbol:r.indent?null:"ellipsis"}).opacity(0.58).onTap(()=>show(item().limit+5)))
      if(r.folder){
        const toggle=()=>item().space?activate(item()):show(item().limit?0:5)
        return hitRow(Row({title:()=>item().title,
          symbol:()=>!item().space&&item().limit?"folder.fill":"folder"})
          .help(()=>native()?"":projectPreview(item())).onTap(toggle)
          .contextMenu(()=>[
            Button(item().pinned?"Unpin":"Pin",()=>pin({...pins(),[r.key]:!item().pinned})),
            ...(item().count>5?[Button(item().limit>=item().count?"Show first 5 chats":"Show all chats",
              ()=>show(item().limit>=item().count?5:item().count))]:[])
          ]))
      }
      if(r.workspace)return hitRow(ZStack([
        Row({title:" ",selected:()=>selection()?.space===r.space}),
        HStack({spacing:6},[
          Text(()=>item().auto&&selection()?.space===r.space
            ?focusedChat()?.title||item().title:item().title).font("body").lineLimit(1).truncation("tail"),
          Spacer(),
          ()=>item().shortcut?ZStack([
            RoundedRectangle({cornerRadius:3}).stroke("#9198A1").strokeWidth(1).frame({width:16,height:16}).opacity(.36),
            Text(()=>item().shortcut).font(10).weight("medium").monospaced().color("#9198A1")
          ]).frame({width:16,height:16}).layoutPriority(1):null
        ]).frame({maxWidth:"infinity",alignment:"leading"}).paddingHorizontal(8)
      ]).onTap(()=>activate(item())))
      const selected=()=>!!r.chat&&selection()?.chat===r.chat
      const row=Row({title:r.chat?" ":()=>indent+item().title,symbol:r.folder?"folder":null,selected})
      if(r.chat)return hitRow(ZStack([
        row.padding(()=>({trailing:item().unread?16:0})),
        chatTitle(item,indent),
        Circle().fill("#388BFD").frame({width:8,height:8})
          .position({unit:"fraction",x:0.94,y:.5}).opacity(()=>item().unread?1:0)
      ]).help(()=>chatPreview(item(),now())).onTap(()=>activate(item())))
      return hitRow(row.onTap(()=>activate(item())))
    })
  ])
}
function winterRow() {
  const [mode, change] = signal(0)
  const [now, tick] = signal(Date.now())
  cmux.timer.every(15000, () => tick(Date.now()))
  const countdown = () => {
    const minutes = Math.ceil((new Date(2027,0,1).getTime()-now())/60000)
    if (minutes <= 0) return "Happy New Year!"
    const pad = n => String(n).padStart(2,"0")
    return Math.floor(minutes/1440)+"d "+pad(Math.floor(minutes/60)%24)+":"+pad(minutes%60)
  }
  const rows = [
    "*","***","*",
    "h","hgg","hhogg","hgggggd","ddggd",
    "hhggggd","hggggoogg","hhoogggggdd","ddgggdddd",
    "hhgggggoogg","hgggoogggggdd","hhgggggggggoogg","ddgggddddgggddd",
    "btt","btt"
  ]
  const colors = {"*":"#F2CC60",h:"#70D995",g:"#2EAF61",d:"#187147",b:"#CD905B",t:"#94552D"}
  const tree = rows.map(row=>HStack({spacing:0},[Spacer(),...row.match(/(.)\1*/g).map(run=>{
    const c = run[0]
    const shade = c==="o" ? ()=>["#FF474D","#F2CC60",colors.g][mode()] : colors[c]
    return Rectangle().frame({width:run.length*2,height:2}).fill(shade)
  }),Spacer()]).frame({height:2}))
  return HStack({spacing:8},[
    VStack({spacing:0},tree).frame({width:32,height:36}),
    Text("2027").font("caption").monospaced().color("secondary").lineLimit(1),
    Spacer(),
    Text(countdown).font("caption").monospaced().color("primary").lineLimit(1)
  ]).paddingHorizontal(8).frame({maxWidth:"infinity",height:40})
    .onTap(()=>change((mode()+1)%3))
}
const chartIntervals = 12
const [sample,update] = signal(null)
function report({usage}) {
  if(usage.startsWith("[")){
    const [reading,space,chat,repos,details,list]=JSON.parse(usage)
    if(list){
      for(const id of claimed)if(!list.some(w=>w.id===id))claimed.delete(id)
      const next=list.map(w=>{
        const old=windows().find(o=>o.id===w.id)
        return old&&old.space===w.space&&old.chat===w.chat&&old.details?.title===w.details?.title&&
          old.details?.cwd===w.details?.cwd&&old.workspaces?.length===w.workspaces?.length&&
          (!w.workspaces||w.workspaces.every((id,i)=>old.workspaces[i]===id))?old:w
      })
      if(next.length!==windows().length||next.some((w,i)=>w!==windows()[i]))setWindows(next)
    }
    if(repos)setRepositories(repos)
    const prev=globalFocus()
    if(prev?.space!==space||prev?.chat!==chat||prev?.details?.title!==details?.title||
       prev?.details?.cwd!==details?.cwd)setGlobalFocus({space,chat,details})
    if(!reading)return reply()
    usage=reading
  }
  const [cpu,ram] = String(usage).split(",").map(Number)
  if (![cpu,ram].every(v => Number.isFinite(v) && v>=0 && v<=100)) throw Error("Invalid usage")
  const at = Date.now()
  const previous = sample()
  const history = previous && at-previous.at < 11000 ? previous.history.slice(-chartIntervals) : []
  history.push({cpu,ram})
  update({cpu,ram,at,history})
  return reply()
}
function renderSection() {
  cmux.timer.every(5000, () => {
    const last = sample()
    if (last && Date.now() - last.at > 16000) update(null)
  })
  function chart(key) {
    const motion = {duration:0.7, curve:'easeInOut'}
    const step = 150 / chartIntervals
    const tone = cmux.theme.accent
    const points = computed(() => {
      const values = (sample()?.history || []).map(row=>row[key])
      const lo = Math.min(...values), hi = Math.max(...values)
      const scale = Math.max(key === "cpu" ? 35 : 12,hi-lo)
      // Connect the actual samples directly, one native segment per interval.
      return values.map(v=>7*(lo+hi-2*v)/scale)
    })
    const parts = [Rectangle().frame({maxWidth:"infinity",height:1}).fill(cmux.theme.separator).opacity(.35)]
    for(let i=0;i<chartIntervals;i++) {
      const end = () => points().length-chartIntervals+i
      const dy = () => end()>0 ? points()[end()]-points()[end()-1] : 0
      parts.push(ZStack([Capsule().fill(tone)
        .frame(()=>({width:Math.hypot(step,dy())+1.35,height:1.5}))
        .rotation(()=>Math.atan2(dy(),step)*180/Math.PI).animation(motion)])
        .position({unit:"fraction",x:(i+.5)/chartIntervals,y:.5})
        .offset(()=>({y:end()>0 ? points()[end()]-dy()/2 : 0}))
        .opacity(()=>end()>0 ? 1 : 0).animation(motion))
    }
    parts.push(Circle().fill(tone).frame({width:4,height:4})
      .position({unit:"fraction",x:1,y:.5})
      .offset(()=>({y:points()[points().length-1] || 0})).opacity(()=>sample()?1:0).animation(motion))
    return ZStack(parts).frame({minWidth:0,maxWidth:"infinity",height:18})
  }
  function meter(label,key) {
    return ZStack([
      chart(key).paddingHorizontal(39).offset({x:-4}),
      HStack({spacing:0},[
        Text(label).font("caption").monospaced().color("secondary")
          .lineLimit(1).frame({width:28,alignment:"leading"}),
        Rectangle().frame({minWidth:0,maxWidth:"infinity",height:1}).opacity(0),
        Text(()=>sample() ? sample()[key]+"%" : "—").font("caption").monospaced()
          .lineLimit(1).frame({width:36,alignment:"trailing"})
      ]).frame({maxWidth:"infinity",height:18})
    ]).frame({maxWidth:"infinity",height:18})
  }
  const meters = ZStack([
    Rectangle().fill("#00000069").frame({height:64}).cornerRadius(7),
    VStack({spacing:4},[meter("CPU","cpu"),meter("RAM","ram")])
      .padding(8).background(cmux.theme.hover).cornerRadius(16)
  ]).frame({height:56}).clipped(false)
  return VStack({spacing:4}, [winterRow(),meters])
}
globalThis.__cmuxAppExports = {renderSection,report,renderProjects,projectCard}
