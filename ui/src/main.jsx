import React, { useEffect, useRef, useState } from "react"
import { createRoot } from "react-dom/client"
import {
  AppWindow, ArrowUpRight, Battery, Blend, CircleAlert, Clock, Command, Eye, EyeOff, SlidersHorizontal, Wifi,
  Layers2, ListFilter, Plus, RefreshCw, Search, ShieldCheck, Trash2, X,
} from "lucide-react"
import { Alert, Button, Input, Label, Switch, Tabs, TabsList, TabsTrigger } from "./components/ui/shadcn"
import brandIcon from "./assets/clearmenu.svg"
import "./style.css"

const initialState = {
  items: [], profiles: [], selected: "", trusted: false, available: true,
  busy: false, scanning: false, error: "", revealUntil: 0, shortcut: false, hideNewItems: true, hideLiveActivities: false, activityPaused: false,
}

function send(action, payload) {
  window.webkit?.messageHandlers?.clearMenu?.postMessage({ action, ...payload })
}

const systemIcons = {
  "system:battery": Battery,
  "system:clock": Clock,
  "system:control-center": SlidersHorizontal,
  "system:wifi": Wifi,
}

function AppIcon({ item }) {
  const Icon = systemIcons[item.id] ?? AppWindow
  return item.icon
    ? <img className="app-icon" src={item.icon} alt="" />
    : <span className="app-icon app-glyph"><Icon size={17} /></span>
}

function App() {
  const [state, setState] = useState(initialState)
  const [connected, setConnected] = useState(false)
  const [query, setQuery] = useState("")
  const [filter, setFilter] = useState("all")
  const [creating, setCreating] = useState(false)
  const [name, setName] = useState("")
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [seconds, setSeconds] = useState(0)
  const search = useRef(null)

  useEffect(() => {
    window.clearMenuUpdate = snapshot => {
      setConnected(true)
      setState(snapshot)
    }
    const focusSearch = () => {
      search.current?.focus()
      search.current?.select()
    }
    const shortcut = event => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault()
        focusSearch()
      }
    }
    window.addEventListener("clearmenu-search", focusSearch)
    window.addEventListener("keydown", shortcut)
    send("ready")
    return () => {
      delete window.clearMenuUpdate
      window.removeEventListener("clearmenu-search", focusSearch)
      window.removeEventListener("keydown", shortcut)
    }
  }, [])

  useEffect(() => {
    const update = () => setSeconds(Math.max(0, Math.ceil((state.revealUntil - Date.now()) / 1000)))
    update()
    if (!state.revealUntil) return
    const interval = setInterval(update, 250)
    return () => clearInterval(interval)
  }, [state.revealUntil])

  const profile = state.profiles.find(item => item.id === state.selected)
  const hiddenCount = profile?.count ?? 0
  const visibleCount = state.items.filter(item => !item.hidden && !systemIcons[item.id]).length
  const revealed = state.revealUntil > 0
  const controlsDisabled = !connected || state.busy || !state.available
  const duplicate = state.profiles.some(profile => profile.name.toLowerCase() === name.trim().toLowerCase())
  const matches = state.items.filter(item =>
    (filter === "all" || item.hidden === (filter === "hidden"))
    && item.name.toLowerCase().includes(query.trim().toLowerCase()),
  )

  function choose(id) {
    setConfirmDelete(false)
    setCreating(false)
    setQuery("")
    setFilter("all")
    send("select", { id })
  }

  function create(event) {
    event.preventDefault()
    if (!name.trim() || duplicate || controlsDisabled) return
    send("create", { name })
    setCreating(false)
    setName("")
  }

  return (
    <div className="app-shell">
      <aside className="sidebar" aria-label="ClearMenu sidebar">
        <div className="wordmark"><img className="brand-icon" src={brandIcon} alt="" />ClearMenu</div>
        <nav aria-label="Layouts" className="layout-nav">
          <div className="nav-label"><span>Layouts</span><Button size="icon" variant="ghost" aria-label="New layout" className="size-7" disabled={controlsDisabled || state.profiles.length >= 20} onClick={() => { setName(""); setCreating(true); setConfirmDelete(false) }}><Plus /></Button></div>
          {state.profiles.map(item => (
            <Button key={item.id} variant="ghost" aria-current={item.id === state.selected ? "true" : undefined}
              className="layout-button" disabled={controlsDisabled} onClick={() => choose(item.id)}>
              {item.id === "focus" ? <Blend /> : <Layers2 />}<span className="layout-name">{item.name}</span>
              {item.count > 0 && <span className="layout-count">{item.count}</span>}
            </Button>
          ))}
        </nav>
        <div className="sidebar-footer">
          <span className="privacy-mark"><ShieldCheck size={17} /></span>
          <div><strong>Screen Recording off</strong><span>ClearMenu never requests it.</span></div>
        </div>
      </aside>

      <main className="main-surface">
        <header className="main-header">
          <h1>Menu bar</h1>
          <Button variant={revealed ? "default" : "outline"} disabled={controlsDisabled || (!hiddenCount && !revealed)}
            onClick={() => send(revealed ? "endReveal" : "reveal")}>
            <Eye />{revealed ? `Hide again · ${seconds}s` : "Reveal all"}
          </Button>
        </header>

        <div className="main-content">
          {state.error && <Alert className="error-alert"><CircleAlert size={18} /><span>{state.error}</span><Button variant="outline" size="sm" disabled={state.busy} onClick={() => send("retry")}>Retry</Button></Alert>}
          {!state.available && <Alert className="error-alert"><CircleAlert size={18} /><span>Menu bar controls are unavailable on this macOS version.</span></Alert>}

          <section className="layout-summary" aria-label="Active layout">
            <div className="summary-main">
              <span className="summary-icon"><Layers2 size={21} strokeWidth={1.8} /></span>
              <div className="summary-text"><h2>{profile?.name ?? "Current layout"}</h2>
              <div className="summary-counts">
                {state.trusted && <span><span className="status-dot" />{visibleCount} visible</span>}
                {(state.trusted || hiddenCount > 0)
                  ? <span><span className="status-dot hidden-dot" />{hiddenCount} hidden by this layout</span>
                  : <span>{connected ? "App counts need Accessibility" : "Loading app counts…"}</span>}
              </div></div>
              {profile && profile.id !== "everyday" &&
                <Button className="delete-button" size="icon" variant="ghost" aria-label={`Delete ${profile.name}`} disabled={controlsDisabled} onClick={() => { setConfirmDelete(true); setCreating(false) }}><Trash2 /></Button>}
            </div>
            {revealed && <div className="summary-note"><Eye size={15} />All apps revealed temporarily</div>}
            {confirmDelete && <div className="inline-form">
              <span>Delete <strong>{profile?.name}</strong>?</span>
              <Button size="sm" variant="ghost" onClick={() => setConfirmDelete(false)}>Cancel</Button>
              <Button size="sm" variant="destructive" disabled={controlsDisabled} onClick={() => { send("delete", { id: profile.id }); setConfirmDelete(false) }}>Delete layout</Button>
            </div>}
            {creating && <form className="inline-form new-layout" onSubmit={create}>
              <div className="new-layout-field"><Label htmlFor="layout-name">New layout</Label>
                <Input autoFocus id="layout-name" value={name} maxLength={32} placeholder="Layout name" onChange={event => setName(event.target.value)} aria-invalid={duplicate} />
                {duplicate && <span className="field-error">That layout name is already in use.</span>}
              </div>
              <Button size="sm" variant="ghost" onClick={() => setCreating(false)} type="button">Cancel</Button>
              <Button size="sm" disabled={!name.trim() || duplicate || controlsDisabled} type="submit">Create</Button>
            </form>}
          </section>

          <section className="items-section" aria-labelledby="items-heading">
            <div className="items-heading"><h2 id="items-heading">Menu bar items</h2>
              <Button variant="ghost" size="icon" aria-label="Refresh menu bar apps" title="Refresh menu bar apps" disabled={!state.trusted || state.scanning} onClick={() => send("scan")}><RefreshCw className={state.scanning ? "spinning" : ""} /></Button>
            </div>
            {!state.trusted && connected && <Alert className="permission">
              <span className="permission-icon"><ShieldCheck size={19} /></span>
              <div><strong>Allow Accessibility</strong><p>ClearMenu uses Accessibility to find menu bar apps. Enable ClearMenu in System Settings to get started.</p></div>
              <Button variant="outline" size="sm" onClick={() => send("permission")}>Open Settings <ArrowUpRight /></Button>
            </Alert>}
            <div className="toolbar">
              <div className="search-field">
                <Search size={16} aria-hidden="true" />
                <Input ref={search} type="search" aria-label="Search menu bar apps" placeholder="Search apps" value={query}
                  onChange={event => setQuery(event.target.value)} onKeyDown={event => { if (event.key === "Escape") setQuery("") }} />
                {query ? <Button className="clear-search size-6" variant="ghost" size="icon" aria-label="Clear search" onClick={() => { setQuery(""); search.current?.focus() }}><X /></Button>
                  : <kbd className="search-hint"><Command size={12} />K</kbd>}
              </div>
              <Tabs value={filter} onValueChange={setFilter}>
                <TabsList aria-label="Filter by visibility">
                  <TabsTrigger value="all">All</TabsTrigger>
                  <TabsTrigger value="visible">Visible</TabsTrigger>
                  <TabsTrigger value="hidden">Hidden</TabsTrigger>
                </TabsList>
              </Tabs>
            </div>

            <div className="item-list" role="region" aria-label="Matching menu bar apps" aria-busy={state.scanning}>
              {matches.length ? <ul>{matches.map(item =>
                <li key={item.id} className="item">
                  <AppIcon item={item} />
                  <div className="item-name"><strong>{item.name}</strong>{systemIcons[item.id] && <span>System control</span>}</div>
                  <span className="item-visibility">{item.hidden ? <EyeOff size={15} /> : <Eye size={15} />}{state.pendingToggle?.id === item.id
                    ? (state.pendingToggle.hidden ? "Hiding…" : "Showing…")
                    : item.hidden ? "Hidden" : systemIcons[item.id] ? "Allowed" : "Visible"}</span>
                  <Switch aria-label={`Show ${item.name} in menu bar`}
                    checked={state.pendingToggle?.id === item.id ? !state.pendingToggle.hidden : !item.hidden}
                    disabled={controlsDisabled} onCheckedChange={() => send("toggle", { id: item.id })} />
                </li>,
              )}</ul> : <div className="empty-state">
                <span className="empty-icon">{query ? <Search size={22} /> : <ListFilter size={22} />}</span>
                <strong>{!connected ? "Connecting to ClearMenu" : query ? "No matching apps" : state.scanning ? "Looking for menu bar apps" : !state.trusted ? "Waiting for Accessibility" : filter === "hidden" ? "No hidden apps" : "No apps found"}</strong>
                <p>{query ? "Try a different search or visibility filter." : !state.trusted && connected ? "Apps will appear here after you grant access." : state.trusted && !state.scanning ? "Apps with menu bar icons appear here when they’re running." : ""}</p>
              </div>}
            </div>
          </section>
          <section className="preferences" aria-labelledby="preferences-heading">
            <h2 id="preferences-heading">Preferences</h2>
            <div className="preference-list">
              <div className="auto-hide-setting">
                <div>
                  <Label htmlFor="hide-new-items">Hide new items</Label>
                  <p>Automatically hide new app icons in all layouts.</p>
                </div>
                <Switch id="hide-new-items" checked={state.hideNewItems} disabled={controlsDisabled}
                  onCheckedChange={enabled => send("hideNewItems", { enabled })} />
              </div>

              <div className="auto-hide-setting">
                <div>
                  <Label htmlFor="hide-live-activities">Hide Live Activities</Label>
                  <p>Allow ClearMenu to hide Live Activities with your layout.</p>
                </div>
                <Switch id="hide-live-activities" checked={state.hideLiveActivities} disabled={controlsDisabled}
                  onCheckedChange={enabled => send("hideLiveActivities", { enabled })} />
              </div>
              {state.activityPaused && state.nativeHidingUnavailable && !revealed && <Alert className="mt-3 error-alert">
                <span>ClearMenu can’t access macOS menu bar switches. Hidden apps may appear during Live Activities.</span>
                <Button variant="outline" size="sm" onClick={() => send("fullDiskAccess")}>Open Settings</Button>
                <Button variant="outline" size="sm" onClick={() => send("retryNativeHiding")}>Retry</Button>
              </Alert>}
              {state.activityPaused && state.activityUsesNativeHiding && !revealed && <Alert className="mt-3">
                App hiding is active. macOS controls may stay visible during Live Activities.
              </Alert>}
            </div>
          </section>
        </div>

        <footer className="footer"><span>{!state.trusted && !matches.length ? "App discovery unavailable" : state.scanning ? "Scanning…" : `${matches.length} ${matches.length === 1 ? "app" : "apps"}`}</span>
          {state.shortcut && <span><kbd>⌥⌘M</kbd> Open search</span>}
        </footer>
      </main>
    </div>
  )
}

createRoot(document.getElementById("root")).render(<App />)
