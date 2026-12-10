#!/usr/bin/env node
// SEO checks for website/, run by scripts/site-check.sh (or on its own: node scripts/site-seo.mjs).
// Prints "ok:" / "FAIL:" lines and exits 1 on any failure. No dependencies.
//  - every page: one <title> (≤ 60 chars) and meta description (≤ 155), both unique; canonical (not on 404),
//    og:title/description/url/image, twitter:card, icon and apple-touch-icon; og:url matches the canonical
//  - JSON-LD: every block parses; the types each page must carry; FAQPage matches the visible FAQ word for word
//  - sitemap.xml lists exactly the indexable pages; robots.txt and llms.txt exist and say what they must
//  - every local link in the guides (articles/) resolves, #anchors included
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const SITE = "https://swatch.lajward.dev/";
const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "website");

/** Visible text of an HTML fragment: tags dropped, entities decoded, whitespace collapsed. */
export function text(html) {
  const named = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", hellip: "…", rsquo: "’", lsquo: "‘", ldquo: "“", rdquo: "”", mdash: "—", ndash: "–", rarr: "→", middot: "·" };
  return html.replace(/<[^>]*>/g, " ")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(+n))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
    .replace(/&([a-z]+);/g, (m, n) => named[n] ?? m)
    .replace(/\s+/g, " ").trim();
}

/** The questions and answers of a page's visible FAQ (`.faq` > details > summary + .ans). */
export function visibleFaq(html) {
  const out = [];
  const re = /<details>\s*<summary>([\s\S]*?)<\/summary>\s*<div class="ans">([\s\S]*?)<\/div>\s*<\/details>/g;
  let m;
  while ((m = re.exec(html))) out.push({ q: text(m[1]), a: text(m[2]) });
  return out;
}

/** A FAQPage object built from a page's visible FAQ. */
export function faqPage(html) {
  return { "@context": "https://schema.org", "@type": "FAQPage",
    mainEntity: visibleFaq(html).map(({ q, a }) => ({ "@type": "Question", name: q, acceptedAnswer: { "@type": "Answer", text: a } })) };
}

export function pages() {
  const list = [];
  for (const dir of ["", "articles/"]) {
    for (const f of fs.readdirSync(path.join(ROOT, dir)).sort()) if (f.endsWith(".html")) list.push(dir + f);
  }
  return list;
}

/** The public URL of a page, the way canonical links write it (no .html, index → folder). */
export function urlOf(rel) {
  const p = rel.replace(/(^|\/)index\.html$/, "$1").replace(/\.html$/, "");
  return SITE + p;
}

function main() {
  let failed = false;
  const bad = msg => { console.log("FAIL: " + msg); failed = true; };
  const ok = msg => console.log("ok:   " + msg);
  const meta = (html, attr, name) => {
    const m = html.match(new RegExp(`<meta ${attr}="${name}" content="([^"]*)"`));
    return m ? m[1] : null;
  };

  const titles = new Map(), descs = new Map(), indexable = [];
  const need = {
    "index.html": ["Organization", "WebSite", "SoftwareApplication", "FAQPage"],
    "download.html": ["SoftwareApplication"],
    "support.html": ["FAQPage"],
    "articles/index.html": ["BreadcrumbList"],
  };

  for (const rel of pages()) {
    const html = fs.readFileSync(path.join(ROOT, rel), "utf8");
    const head = (html.match(/<head>([\s\S]*?)<\/head>/) || [, ""])[1];
    const noindex = /<meta name="robots" content="noindex/.test(head);
    const titleM = head.match(/<title>([^<]*)<\/title>/g) || [];
    if (titleM.length !== 1) { bad(`${rel}: ${titleM.length} titles`); continue; }
    const title = text(titleM[0]);
    if (title.length > 60) bad(`${rel}: title is ${title.length} chars (max 60): ${title}`);
    if (titles.has(title)) bad(`${rel}: same title as ${titles.get(title)}`); titles.set(title, rel);
    const desc = meta(head, "name", "description");
    if (!desc) bad(`${rel}: no meta description`);
    else {
      if (text(desc).length > 155) bad(`${rel}: description is ${text(desc).length} chars (max 155)`);
      if (descs.has(desc)) bad(`${rel}: same description as ${descs.get(desc)}`); descs.set(desc, rel);
    }
    for (const p of ["og:title", "og:description", "og:url", "og:image"]) if (!meta(head, "property", p)) bad(`${rel}: no ${p}`);
    if (!/^https:\/\/swatch\.lajward\.dev\/assets\/og\.png$/.test(meta(head, "property", "og:image") || "")) bad(`${rel}: og:image is not the site's og.png`);
    if (!meta(head, "name", "twitter:card")) bad(`${rel}: no twitter:card`);
    if (!/<link rel="icon" href="[./]*assets\/icon-64\.png"/.test(head)) bad(`${rel}: no icon-64 favicon`);
    if (!/<link rel="apple-touch-icon" href="[./]*assets\/icon-180\.png"/.test(head)) bad(`${rel}: no apple-touch-icon`);
    const canon = (head.match(/<link rel="canonical" href="([^"]+)">/) || [])[1];
    if (rel === "404.html") {
      if (!noindex) bad("404.html is not noindex");
    } else {
      if (noindex) bad(`${rel} is noindex`);
      if (canon !== urlOf(rel)) bad(`${rel}: canonical ${canon} should be ${urlOf(rel)}`);
      if (meta(head, "property", "og:url") !== canon) bad(`${rel}: og:url differs from the canonical`);
      indexable.push(canon);
    }

    // JSON-LD
    const types = [];
    for (const m of html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)) {
      let o;
      try { o = JSON.parse(m[1]); } catch (e) { bad(`${rel}: JSON-LD does not parse: ${e.message}`); continue; }
      if (o["@context"] !== "https://schema.org") bad(`${rel}: JSON-LD without the schema.org @context`);
      types.push(o["@type"]);
      if (o["@type"] === "SoftwareApplication") {
        if (o.operatingSystem !== "macOS 14, iOS 18") bad(`${rel}: SoftwareApplication.operatingSystem is "${o.operatingSystem}"`);
        if (o.applicationCategory !== "DeveloperApplication") bad(`${rel}: SoftwareApplication.applicationCategory`);
        if ("offers" in o || /price/i.test(m[1])) bad(`${rel}: SoftwareApplication carries offers or a price`);
      }
      if (o["@type"] === "FAQPage" && JSON.stringify(o.mainEntity) !== JSON.stringify(faqPage(html).mainEntity))
        bad(`${rel}: FAQPage JSON-LD does not match the visible FAQ`);
      if (o["@type"] === "Article") {
        for (const k of ["headline", "dateModified", "author", "publisher", "image"]) if (!o[k]) bad(`${rel}: Article has no ${k}`);
        if (o.mainEntityOfPage !== canon) bad(`${rel}: Article.mainEntityOfPage differs from the canonical`);
      }
      if (o["@type"] === "BreadcrumbList") {
        const last = o.itemListElement?.at(-1);
        if (!last || last.item !== canon) bad(`${rel}: the breadcrumb does not end at this page`);
      }
    }
    const want = need[rel] || (rel.startsWith("articles/") ? ["Article", "BreadcrumbList"] : []);
    for (const t of want) if (!types.includes(t)) bad(`${rel}: no ${t} JSON-LD`);
    if (visibleFaq(html).length && ["index.html", "support.html"].includes(rel) && !types.includes("FAQPage")) bad(`${rel}: FAQ without FAQPage`);

    // Local links in the guides resolve.
    if (rel.startsWith("articles/")) {
      for (const [, href] of html.matchAll(/href="([^"]+)"/g)) {
        if (/^(https?:|mailto:)/.test(href)) continue;
        const [file, anchor] = href.split("#");
        let target = file ? path.join(ROOT, path.dirname(rel), file) : path.join(ROOT, rel);
        if (file.endsWith("/")) target = path.join(target, "index.html");
        if (!fs.existsSync(target)) { bad(`${rel} → ${href} (no file)`); continue; }
        if (anchor && !fs.readFileSync(target, "utf8").includes(`id="${anchor}"`)) bad(`${rel} → ${href} (no #${anchor})`);
      }
    }
  }
  ok(`titles, descriptions, canonical, og and twitter tags, icons and JSON-LD checked on ${pages().length} pages`);

  // sitemap.xml: exactly the indexable pages.
  const sm = fs.existsSync(path.join(ROOT, "sitemap.xml")) ? fs.readFileSync(path.join(ROOT, "sitemap.xml"), "utf8") : "";
  if (!sm) bad("website/sitemap.xml is missing");
  else {
    const locs = [...sm.matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => m[1]);
    const missing = indexable.filter(u => !locs.includes(u)), extra = locs.filter(u => !indexable.includes(u));
    if (missing.length) bad("sitemap.xml lacks " + missing.join(", "));
    if (extra.length) bad("sitemap.xml lists pages that are not indexable html: " + extra.join(", "));
    if (new Set(locs).size !== locs.length) bad("sitemap.xml lists a page twice");
    if ((sm.match(/<lastmod>/g) || []).length !== locs.length) bad("sitemap.xml: every url needs a lastmod");
    ok(`sitemap.xml lists the ${indexable.length} indexable pages`);
  }

  // robots.txt and llms.txt.
  const robots = fs.existsSync(path.join(ROOT, "robots.txt")) ? fs.readFileSync(path.join(ROOT, "robots.txt"), "utf8") : "";
  if (!robots) bad("website/robots.txt is missing");
  else {
    if (!robots.includes(`Sitemap: ${SITE}sitemap.xml`)) bad("robots.txt has no Sitemap line");
    for (const b of ["GPTBot", "OAI-SearchBot", "ClaudeBot", "Claude-SearchBot", "PerplexityBot", "Google-Extended", "Applebot-Extended"])
      if (!new RegExp(`User-agent: ${b}\\nAllow: /`).test(robots)) bad(`robots.txt does not allow ${b}`);
    if (/^Disallow: \/\s*$/m.test(robots)) bad("robots.txt disallows the whole site");
    ok("robots.txt checked");
  }
  const llms = fs.existsSync(path.join(ROOT, "llms.txt")) ? fs.readFileSync(path.join(ROOT, "llms.txt"), "utf8") : "";
  if (!llms) bad("website/llms.txt is missing");
  else {
    if (!/^# Session Watch\n\n> /.test(llms)) bad("llms.txt must start with '# Session Watch' and a '> ' summary");
    for (const u of llms.match(/\]\((https:\/\/swatch\.lajward\.dev\/[^)]*)\)/g) || []) {
      const url = u.slice(2, -1);
      if (!indexable.includes(url) && !/\/(sitemap\.xml|llms\.txt)$/.test(url)) bad(`llms.txt links to ${url}, which is not a page`);
    }
    ok("llms.txt checked");
  }
  process.exit(failed ? 1 : 0);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
