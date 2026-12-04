import { defineConfig } from "vite"
import tailwindcss from "@tailwindcss/vite"

// WKWebView loads the bundled page from file://. Use a classic script so
// WebKit doesn't fetch the entry point as a cross-origin JavaScript module.
const localPage = {
  name: "clearmenu-local-page",
  apply: "build",
  transformIndexHtml: {
    order: "post",
    handler(html) {
      return html.replace('<script type="module" crossorigin', "<script defer")
        .replace('<link rel="stylesheet" crossorigin', '<link rel="stylesheet"')
    },
  },
}

export default defineConfig({
  base: "./",
  plugins: [tailwindcss(), localPage],
  build: { modulePreload: false },
})
