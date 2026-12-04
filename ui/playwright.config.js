import { defineConfig, devices } from "@playwright/test"

export default defineConfig({
  testDir: "./tests",
  outputDir: "../test-results/web",
  use: { baseURL: "http://127.0.0.1:4186", ...devices["Desktop Safari"] },
  webServer: {
    command: "node node_modules/vite/bin/vite.js preview --host 127.0.0.1 --port 4186 --strictPort",
    url: "http://127.0.0.1:4186",
  },
})
