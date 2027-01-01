import { defineConfig } from "vitepress";
import {
  base,
  homeTitle,
  siteUrl,
  socialCard,
  writeSocialCard,
} from "./social-images.mjs";

const repository = "https://github.com/plu/simvcr";
const siteDescription =
  "Records the network traffic of UI tests in the iOS Simulator, one recording per test, and replays it without any network.";

export default defineConfig({
  title: "simvcr",
  description: siteDescription,
  base,
  cleanUrls: true,
  // Design documents, not part of the site.
  srcExclude: ["superpowers/**"],
  head: [
    [
      "link",
      { rel: "icon", href: `${base}favicon.svg`, type: "image/svg+xml" },
    ],
    ["link", { rel: "icon", href: `${base}favicon.ico`, sizes: "any" }],
    [
      "link",
      {
        rel: "apple-touch-icon",
        href: `${base}apple-touch-icon.png`,
        sizes: "180x180",
      },
    ],
    ["link", { rel: "manifest", href: `${base}site.webmanifest` }],
    ["meta", { name: "theme-color", content: "#2222dd" }],
  ],
  transformHead({ pageData, siteConfig }) {
    const title =
      pageData.relativePath === "index.md" ? homeTitle : pageData.title;
    const description = pageData.description || siteDescription;
    const card = socialCard(title);
    writeSocialCard(siteConfig.outDir, card);
    const image = new URL(card.path, siteUrl).toString();
    const url = new URL(
      pageData.relativePath.replace(/index\.md$/, "").replace(/\.md$/, ""),
      siteUrl,
    ).toString();
    const alt = `${title} — simvcr`;

    return [
      ["link", { rel: "canonical", href: url }],
      ["meta", { property: "og:type", content: "website" }],
      ["meta", { property: "og:site_name", content: "simvcr" }],
      ["meta", { property: "og:locale", content: "en_US" }],
      ["meta", { property: "og:url", content: url }],
      ["meta", { property: "og:title", content: title }],
      ["meta", { property: "og:description", content: description }],
      ["meta", { property: "og:image", content: image }],
      ["meta", { property: "og:image:width", content: "1200" }],
      ["meta", { property: "og:image:height", content: "630" }],
      ["meta", { property: "og:image:alt", content: alt }],
      ["meta", { name: "twitter:card", content: "summary_large_image" }],
      ["meta", { name: "twitter:title", content: title }],
      ["meta", { name: "twitter:description", content: description }],
      ["meta", { name: "twitter:image", content: image }],
      ["meta", { name: "twitter:image:alt", content: alt }],
    ];
  },
  themeConfig: {
    logo: "/logo.svg",
    nav: [
      { text: "Docs", link: "/getting-started" },
      { text: "Commands", link: "/commands" },
      { text: "Releases", link: `${repository}/releases` },
    ],
    sidebar: [
      {
        text: "Guide",
        items: [
          { text: "Getting started", link: "/getting-started" },
          { text: "How replay works", link: "/replay" },
          { text: "How simvcr works", link: "/how-it-works" },
          { text: "Limits", link: "/limits" },
        ],
      },
      {
        text: "Reference",
        items: [
          { text: "Commands", link: "/commands" },
          { text: "Settings", link: "/settings" },
        ],
      },
      {
        text: "Project",
        items: [{ text: "Contributing", link: "/contributing" }],
      },
    ],
    outline: { level: [2, 3] },
    socialLinks: [{ icon: "github", link: repository }],
    editLink: {
      pattern: `${repository}/edit/main/docs/:path`,
      text: "Edit this page on GitHub",
    },
    search: { provider: "local" },
  },
});
