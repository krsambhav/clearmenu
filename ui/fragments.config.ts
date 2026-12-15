export default {
  app: { path: ".", include: ["src/**/*.jsx", "src/**/*.css"] },
  govern: { presets: ["universal@2"] },
  tokens: { sources: [{ path: "src/style.css", format: "css" }] },
}
