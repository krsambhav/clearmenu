import { expect, test } from "@playwright/test"

const rows = [
  { id: "com.1password.1password", name: "1Password", hidden: false },
  { id: "com.apple.shortcuts", name: "Shortcuts", hidden: false },
  { id: "com.tinyspeck.slackmacgap", name: "Slack", hidden: true },
  { id: "com.spotify.client", name: "Spotify", hidden: false },
  { id: "us.zoom.xos", name: "Zoom Workplace", hidden: true },
]

const snapshot = {
  items: rows,
  profiles: [{ id: "everyday", name: "Everyday", count: 2 }, { id: "focus", name: "Focus", count: 0 }],
  selected: "everyday", trusted: true, available: true,
  busy: false, scanning: false, error: "", revealUntil: 0, shortcut: true, hideNewItems: true,
}

async function update(page, patch = {}) {
  await page.evaluate(state => window.clearMenuUpdate(state), { ...snapshot, ...patch })
}

async function expectMessages(page, ...messages) {
  expect(await page.evaluate(() => window.messages)).toEqual([{ action: "ready" }, ...messages])
}

test.beforeEach(async ({ page }) => {
  await page.addInitScript(() => {
    window.messages = []
    window.webkit = { messageHandlers: { clearMenu: { postMessage: msg => window.messages.push(msg) } } }
  })
  await page.goto("/")
  await expect.poll(() => page.evaluate(() => typeof window.clearMenuUpdate)).toBe("function")
})

test("loads real rows, counts and privacy text from the native snapshot", async ({ page }) => {
  await update(page)
  await expect(page.getByRole("heading", { name: "Menu bar", exact: true })).toBeVisible()
  await expect(page.getByRole("listitem")).toHaveCount(5)
  await expect(page.getByText("3 visible")).toBeVisible()
  await expect(page.getByText("2 hidden by this layout")).toBeVisible()
  await expect(page.getByText("ClearMenu never requests it.")).toBeVisible()
  await expectMessages(page)
})

test("combines case-insensitive search and filters, and clears with Escape", async ({ page }) => {
  await update(page)
  await page.getByRole("tab", { name: "Hidden" }).click()
  const search = page.getByRole("searchbox")
  await search.fill("  sLaC ")
  await expect(page.getByRole("listitem")).toHaveCount(1)
  await expect(page.getByText("Slack", { exact: true })).toBeVisible()
  await page.getByRole("tab", { name: "Visible" }).click()
  await expect(page.getByText("No matching apps")).toBeVisible()
  await search.press("Escape")
  await expect(page.getByRole("listitem")).toHaveCount(3)
})

test("supports keyboard search, clear and arrow-key filter navigation", async ({ page }) => {
  await update(page)
  const search = page.getByRole("searchbox")
  await page.keyboard.press("Control+k")
  await expect(search).toBeFocused()
  await search.fill("zoom")
  await page.getByRole("button", { name: "Clear search" }).click()
  await expect(search).toBeFocused()
  await expect(search).toBeEmpty()
  await page.getByRole("tab", { name: "All", exact: true }).focus()
  await page.keyboard.press("ArrowRight")
  await expect(page.getByRole("tab", { name: "Visible" })).toHaveAttribute("aria-selected", "true")
})

test("switch previews pending changes and rolls back after failure", async ({ page }) => {
  await update(page)
  const toggle = page.getByRole("switch", { name: "Show Slack in menu bar" })
  await expect(toggle).not.toBeChecked()
  await toggle.click()
  await expectMessages(page, { action: "toggle", id: rows[2].id })
  await update(page, { busy: true, pendingToggle: { id: rows[2].id, hidden: false } })
  await expect(toggle).toBeDisabled()
  await expect(toggle).toBeChecked()
  await expect(page.getByText("Showing…", { exact: true })).toBeVisible()
  await update(page, { error: "macOS did not respond. Try again." })
  await expect(toggle).not.toBeChecked()
  await page.getByRole("button", { name: "Retry" }).click()
  await expectMessages(page, { action: "toggle", id: rows[2].id }, { action: "retry" })
  await update(page, { items: rows.map(item => item.name === "Slack" ? { ...item, hidden: false } : item) })
  await expect(toggle).toBeChecked()
  await toggle.click()
  await update(page, {
    items: rows.map(item => item.name === "Slack" ? { ...item, hidden: false } : item),
    busy: true,
    pendingToggle: { id: rows[2].id, hidden: true },
  })
  await expect(toggle).not.toBeChecked()
  await expect(page.getByText("Hiding…", { exact: true })).toBeVisible()
})

test("switch layouts and reset the search and filters", async ({ page }) => {
  await update(page)
  await page.getByRole("searchbox").fill("zoom")
  await page.getByRole("tab", { name: "Hidden" }).click()
  await page.getByRole("button", { name: "Focus", exact: true }).click()
  await expectMessages(page, { action: "select", id: "focus" })
  await update(page, { selected: "focus", items: rows.map(item => ({ ...item, hidden: false })) })
  await expect(page.getByRole("heading", { name: "Focus" })).toBeVisible()
  await expect(page.getByRole("searchbox")).toBeEmpty()
  await expect(page.getByRole("tab", { name: "All", exact: true })).toHaveAttribute("aria-selected", "true")
})

test("validate a new layout and confirm before deleting a layout", async ({ page }) => {
  await update(page)
  await page.getByRole("button", { name: "New layout" }).click()
  const name = page.getByRole("textbox", { name: "New layout", exact: true })
  await expect(name).toBeFocused()
  await expect(page.getByRole("button", { name: "Create", exact: true })).toBeDisabled()
  await name.fill("everyday")
  await expect(page.getByText("That layout name is already in use.")).toBeVisible()
  await expect(page.getByRole("button", { name: "Create", exact: true })).toBeDisabled()
  await name.fill("Presentation")
  await name.press("Enter")
  await expectMessages(page, { action: "create", name: "Presentation" })
  await update(page, { selected: "focus" })
  await page.getByRole("button", { name: "Delete Focus" }).click()
  await page.getByRole("button", { name: "Cancel" }).click()
  await expectMessages(page, { action: "create", name: "Presentation" })
  await page.getByRole("button", { name: "Delete Focus" }).click()
  await page.getByRole("button", { name: "Delete layout" }).click()
  await expectMessages(page, { action: "create", name: "Presentation" }, { action: "delete", id: "focus" })
})

test("reveal all and hide again send distinct actions", async ({ page }) => {
  await update(page)
  await page.getByRole("button", { name: "Reveal all" }).click()
  await expectMessages(page, { action: "reveal" })
  await update(page, { revealUntil: Date.now() + 15_000 })
  await expect(page.getByText("All apps revealed temporarily")).toBeVisible()
  await page.getByRole("button", { name: /Hide again ·/ }).click()
  await expectMessages(page, { action: "reveal" }, { action: "endReveal" })
})

test("handles permission, scanning and unavailable OS states", async ({ page }) => {
  await update(page, { trusted: false, items: [] })
  await expect(page.getByText("Waiting for Accessibility")).toBeVisible()
  await expect(page.getByText("2 hidden by this layout")).toBeVisible()
  await expect(page.getByText("0 visible")).toHaveCount(0)
  await update(page, { trusted: false, items: [], profiles: snapshot.profiles.map(profile => ({ ...profile, count: 0 })) })
  await expect(page.getByText("App counts need Accessibility")).toBeVisible()
  await expect(page.getByText("0 hidden by this layout")).toHaveCount(0)
  await page.getByRole("button", { name: "Open Settings" }).click()
  await expectMessages(page, { action: "permission" })
  await update(page, { scanning: true, items: [] })
  await expect(page.getByText("Looking for menu bar apps")).toBeVisible()
  await expect(page.getByRole("button", { name: "Refresh menu bar apps" })).toBeDisabled()
  await update(page, { available: false })
  await expect(page.getByText("Menu bar controls are unavailable on this macOS version.")).toBeVisible()
  await expect(page.getByRole("switch", { name: "Show Slack in menu bar" })).toBeDisabled()
})

for (const [width, colorScheme] of [[860, "light"], [420, "dark"]]) {
  test(`renders without overflow at ${width}px in ${colorScheme} mode`, async ({ page }, info) => {
    await page.setViewportSize({ width, height: 660 })
    await page.emulateMedia({ colorScheme, reducedMotion: "reduce" })
    const errors = []
    page.on("pageerror", error => errors.push(error.message))
    await update(page)
    await expect(page.getByRole("listitem")).toHaveCount(5)
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(width)
    expect(errors).toEqual([])
    await page.screenshot({ path: info.outputPath("menu-bar.png"), fullPage: true })
  })
}

test("new app hiding defaults on and follows the saved preference", async ({ page }) => {
  await update(page)
  const toggle = page.getByRole("switch", { name: "Hide new items" })
  await expect(toggle).toBeChecked()
  await toggle.click()
  await expectMessages(page, { action: "hideNewItems", enabled: false })
  await update(page, { hideNewItems: false })
  await expect(toggle).not.toBeChecked()
  await toggle.click()
  await expectMessages(page, { action: "hideNewItems", enabled: false }, { action: "hideNewItems", enabled: true })
})
