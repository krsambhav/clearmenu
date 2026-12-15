import React, { useEffect, useRef, useState } from "react"
import { createRoot } from "react-dom/client"
import {
  AppWindow, ArrowUpRight, Battery, CircleAlert, Clock, Command, Eye, EyeOff, SlidersHorizontal, Wifi,
  ListFilter, RefreshCw, Search, ShieldCheck, X,
} from "lucide-react"
import { Alert, Button, Input, Label, Switch, Tabs, TabsList, TabsTrigger } from "./components/ui/shadcn"
import brandIcon from "./assets/clearmenu.svg"
import "./style.css"

const initialState = {
  items: [], trusted: false, available: true,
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

  const hiddenCount = state.items.filter(item => item.hidden).length
  const allowedCount = state.items.length - hiddenCount
  const revealed = state.revealUntil > 0
  const controlsDisabled = !connected || state.busy || !state.available
  const matches = state.items.filter(item =>
    (filter === "all" || item.hidden === (filter === "hidden"))
    && item.name.toLowerCase().includes(query.trim().toLowerCase()),
  )

  return (
    <main className="main-surface">
      <header className="main-header">
        <div className="heading">
          <img className="brand-icon" src={brandIcon} alt="" />
          <div>
            <h1>Menu bar</h1>
            <div className="summary-counts">
              {revealed ? <span>Temporarily revealed</span> : <>
                {state.trusted && <span>{allowedCount} allowed</span>}
                {(state.trusted || hiddenCount > 0)
                  ? <span>{hiddenCount} hidden</span>
                  : <span>{connected ? "Discovery paused" : "Connecting…"}</span>}
              </>}
            </div>
          </div>
        </div>
        <div className="actions">
          <Button variant="ghost" size="icon" aria-label="Refresh menu bar apps" title="Refresh menu bar apps" disabled={!state.trusted || state.scanning} onClick={() => send("scan")}><RefreshCw className={state.scanning ? "spinning" : ""} /></Button>
          <Button variant={revealed ? "default" : "outline"} disabled={controlsDisabled || (!hiddenCount && !revealed)}
            onClick={() => send(revealed ? "endReveal" : "reveal")}>
            <Eye />{revealed ? `Hide again · ${seconds}s` : "Reveal all"}
          </Button>
        </div>
      </header>

      <div className="main-content">
        {state.error && <Alert className="error-alert"><CircleAlert size={18} /><span>{state.error}</span><Button variant="outline" size="sm" disabled={state.busy} onClick={() => send("retry")}>Retry</Button></Alert>}
        {!state.available && <Alert className="error-alert"><CircleAlert size={18} /><span>Menu bar controls are unavailable on this macOS version.</span></Alert>}

        {state.showWarning && <Alert className="permission">
          <span className="permission-icon"><CircleAlert size={19} /></span>
          <div><strong>Icon still missing?</strong><p>Check that the app is enabled in System Settings → Menu Bar. To let ClearMenu change macOS switches, grant it Full Disk Access.</p></div>
          <Button variant="outline" size="sm" onClick={() => send("fullDiskAccess")}>Full Disk Access <ArrowUpRight /></Button>
        </Alert>}
        <section className="items-section" aria-label="Menu bar items">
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
                <TabsTrigger value="allowed">Allowed</TabsTrigger>
                <TabsTrigger value="hidden">Hidden</TabsTrigger>
              </TabsList>
            </Tabs>
          </div>

          <div className="item-list" role="region" aria-label="Matching menu bar apps" aria-busy={state.scanning}>
            {matches.length ? <ul>{matches.map(item =>
              <li key={item.id} className="item">
                <AppIcon item={item} />
                <div className="item-name"><strong>{item.name}</strong>{systemIcons[item.id] && <span>System control</span>}</div>
                <span className="item-visibility" role="status">{item.checking ? <RefreshCw className="spinning" size={15} /> : item.hidden ? <EyeOff size={15} /> : <Eye size={15} />}{state.pendingToggle?.id === item.id
                  ? (state.pendingToggle.hidden ? "Hiding…" : "Showing…")
                  : item.checking ? (item.hidden ? "Hiding…" : "Showing…")
                    : item.unconfirmed ? "Unconfirmed" : item.hidden ? "Hidden" : "Allowed"}</span>
                  {item.unconfirmed && <Button size="sm" variant="outline" disabled={controlsDisabled}
                    aria-label={`Retry ${item.name}`} onClick={() => send("toggle", { id: item.id, enabled: !item.hidden })}>Retry</Button>}
                <Switch aria-label={`Show ${item.name} in menu bar`}
                  checked={state.pendingToggle?.id === item.id ? !state.pendingToggle.hidden : !item.hidden}
                  disabled={controlsDisabled || item.checking} onCheckedChange={enabled => send("toggle", { id: item.id, enabled })} />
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
                <p>Automatically hide new app icons.</p>
              </div>
              <Switch id="hide-new-items" checked={state.hideNewItems} disabled={controlsDisabled}
                onCheckedChange={enabled => send("hideNewItems", { enabled })} />
            </div>

            <div className="auto-hide-setting">
              <div>
                <Label htmlFor="hide-live-activities">Hide Live Activities</Label>
                <p>Hide Live Activities while menu bar items are hidden.</p>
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

      <footer className="footer"><span>{!state.trusted && !matches.length ? "App discovery unavailable" : state.scanning ? "Scanning…" : `${matches.length} ${matches.length === 1 ? "item" : "items"}`}</span>
        {state.shortcut && <span><kbd>⌥⌘M</kbd> Open search</span>}
      </footer>
    </main>
  )
}

createRoot(document.getElementById("root")).render(<App />)
