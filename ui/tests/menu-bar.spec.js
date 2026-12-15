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
trusted: true, available: true,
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

test("loads real rows, counts and switches from the native snapshot", async ({ page }) => {
  await update(page)
  await expect(page.getByRole("heading", { name: "Menu bar", exact: true })).toBeVisible()
  await expect(page.getByRole("listitem")).toHaveCount(5)
  await expect(page.getByText("3 allowed")).toBeVisible()
  await expect(page.getByText("2 hidden")).toBeVisible()
  await expect(page.getByRole("navigation")).toHaveCount(0)
  await expectMessages(page)
})

test("combines case-insensitive search and filters, and clears with Escape", async ({ page }) => {
  await update(page)
  await page.getByRole("tab", { name: "Hidden" }).click()
  const search = page.getByRole("searchbox")
  await search.fill("  sLaC ")
  await expect(page.getByRole("listitem")).toHaveCount(1)
  await expect(page.getByText("Slack", { exact: true })).toBeVisible()
  await page.getByRole("tab", { name: "Allowed" }).click()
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
  await expect(page.getByRole("tab", { name: "Allowed" })).toHaveAttribute("aria-selected", "true")
})

test("switch previews pending changes and rolls back after failure", async ({ page }) => {
  await update(page)
  const toggle = page.getByRole("switch", { name: "Show Slack in menu bar" })
  await expect(toggle).not.toBeChecked()
  await toggle.click()
  await expectMessages(page, { action: "toggle", id: rows[2].id, enabled: true })
  await update(page, { busy: true, pendingToggle: { id: rows[2].id, hidden: false } })
  await expect(toggle).toBeDisabled()
  await expect(toggle).toBeChecked()
  await expect(page.getByText("Showing…", { exact: true })).toBeVisible()
  await update(page, { error: "macOS did not respond. Try again." })
  await expect(toggle).not.toBeChecked()
  await page.getByRole("button", { name: "Retry" }).click()
  await expectMessages(page, { action: "toggle", id: rows[2].id, enabled: true }, { action: "retry" })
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

test("waits for the icon and retries the same choice without inverting it", async ({ page }) => {
  const item = page.getByRole("switch", { name: "Show Slack in menu bar" })
  await update(page, { items: [{ ...rows[2], hidden: false, checking: true }, rows[0]] })
  await expect(item).toBeDisabled()
  await expect(page.getByText("Showing…")).toBeVisible()
  await expect(page.getByRole("switch", { name: "Show 1Password in menu bar" })).toBeEnabled()
  await update(page, { items: [{ ...rows[2], hidden: false, unconfirmed: true }] })
  await page.getByRole("button", { name: "Retry Slack" }).click()
  await item.click()
  await expectMessages(page, { action: "toggle", id: rows[2].id, enabled: true }, { action: "toggle", id: rows[2].id, enabled: false })
})

test("offers macOS settings when an allowed icon may still be blocked", async ({ page }) => {
  await update(page, { showWarning: true })
  await expect(page.getByText("Icon still missing?")).toBeVisible()
  await page.getByRole("button", { name: "Full Disk Access" }).click()
  await expectMessages(page, { action: "fullDiskAccess" })
  await update(page, { showWarning: false })
  await expect(page.getByText("Icon still missing?")).toHaveCount(0)
})

test("reveal all and hide again send distinct actions", async ({ page }) => {
  await update(page)
  await page.getByRole("button", { name: "Reveal all" }).click()
  await expectMessages(page, { action: "reveal" })
  await update(page, { revealUntil: Date.now() + 15_000 })
  await expect(page.getByText("Temporarily revealed")).toBeVisible()
  await page.getByRole("button", { name: /Hide again ·/ }).click()
  await expectMessages(page, { action: "reveal" }, { action: "endReveal" })
})

test("handles permission, scanning and unavailable OS states", async ({ page }) => {
  await update(page, { trusted: false, items: [] })
  await expect(page.getByText("Waiting for Accessibility")).toBeVisible()
  await expect(page.getByText("Discovery paused")).toBeVisible()
  await expect(page.getByText("0 allowed")).toHaveCount(0)
  await update(page, { trusted: false, items: rows.filter(item => item.hidden) })
  await expect(page.getByText("2 hidden")).toBeVisible()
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
    await page.evaluate(() => document.fonts.ready)
    for (const selector of ["h1", "input", "button", ".item-name strong", "label"]) {
      const style = await page.locator(selector).first().evaluate(el => {
        const { fontFamily, fontWeight } = getComputedStyle(el)
        return [fontFamily, fontWeight, document.fonts.check(fontWeight + ' 13px "Plus Jakarta Sans"')]
      })
      expect(style[0]).toContain("Plus Jakarta Sans")
      expect(Number(style[1])).toBeGreaterThanOrEqual(400)
      expect(style[2]).toBe(true)
    }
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
