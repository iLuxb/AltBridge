#!/usr/bin/env node
// 根据 source-config.json 重建官方源 source.json（Node >= 18，无依赖）。
// - repos：逐仓库拉 GitHub repo + releases，选带 .ipa 的正式版构建条目；
//   旧 source.json 中同仓库条目的真值字段（bundleIdentifier/图标/截图等）优先保留。
// - curated：拉外部源 feed，按 bundleIdentifier 整条纳入精选引用。
// - 安全：单仓库/单精选失败时保留旧条目；应用数缩水过多或 Alxa 缺失时
//   整轮放弃（exit 1，不写文件）；内容无变化时不写文件。
// 用法：node scripts/build-source.mjs [--config 路径] [--source 路径] [--out 路径]
// 环境变量：GITHUB_TOKEN 可选（Actions 中传 secrets.GITHUB_TOKEN 提高限额）。

import { readFile, writeFile, mkdir } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const rootDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
function argValue(name, fallback) {
  const i = args.indexOf(name);
  return i >= 0 && args[i + 1] ? path.resolve(args[i + 1]) : fallback;
}
const configPath = argValue("--config", path.join(rootDir, "source-config.json"));
const sourcePath = argValue("--source", path.join(rootDir, "source.json"));
const outPath = argValue("--out", sourcePath);

const GITHUB_TOKEN = process.env.GITHUB_TOKEN || "";
const ALTBRIDGE_REPO = "iluxb/alxa";
// AltBridge 只保留最新一个 Release，旧版链接随删版失效；自身条目改用
// latest 永久链接，源版本号短暂滞后时下载也永远指向最新版、不会 404。
const ALTBRIDGE_DOWNLOAD_URL =
  "https://github.com/iLuxb/Alxa/releases/latest/download/Alxa.ipa";
// 官方源 website 强制官网：手机旧版本地发布会把 config.website 覆盖回
// GitHub 仓库地址（2026-12-23 实测回归），构建时守卫，不依赖 config。
const OFFICIAL_WEBSITE = "https://alxa-store.pages.dev";

// AltBridge 自身：只保留最新版条目，downloadURL 换永久链接；
// sha256 随版本变化、滞后时会与实际下载不符，故去掉。
function pinAltBridgeVersions(versions) {
  const latest = versions?.[0];
  if (!latest) return versions;
  const { sha256, ...rest } = latest;
  return [{ ...rest, downloadURL: ALTBRIDGE_DOWNLOAD_URL }];
}
const VERSION_DESC_MAX = 4000;

// ---------- 工具 ----------

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function truncate(text, max) {
  const s = String(text ?? "").trim();
  const chars = [...s];
  return chars.length > max ? chars.slice(0, max).join("").trimEnd() + "…" : s;
}

function normalizeTint(value, fallback = "1F6FEB") {
  const s = String(value ?? "").trim().replace(/^#/, "");
  return /^[0-9a-fA-F]{6}$/.test(s) ? s.toUpperCase() : fallback;
}

const CATEGORIES = new Set([
  "developer", "entertainment", "games", "lifestyle", "other",
  "photo-video", "productivity", "social", "utilities",
]);
function normalizeCategory(value, fallback = "developer") {
  let s = String(value ?? "").trim().toLowerCase().replace(/[\s_]+/g, "-");
  const aliases = {
    game: "games", utility: "utilities", "photo-&-video": "photo-video",
    photography: "photo-video", "social-networking": "social",
  };
  s = aliases[s] ?? s;
  return CATEGORIES.has(s) ? s : fallback;
}

function normalizePermissions(value) {
  const base = value && typeof value === "object" && !Array.isArray(value) ? value : {};
  return {
    ...base,
    entitlements: Array.isArray(base.entitlements) ? base.entitlements : [],
    privacy:
      base.privacy && typeof base.privacy === "object" && !Array.isArray(base.privacy)
        ? base.privacy
        : {},
  };
}

// 从 screenshots（字符串数组 / 对象数组 / {iphone,ipad}）与 screenshotURLs 汇总截图 URL。
function screenshotURLsFrom(app) {
  const urls = [];
  const push = (u) => {
    if (typeof u === "string" && u && !urls.includes(u)) urls.push(u);
  };
  const fromItem = (item) => {
    if (typeof item === "string") push(item);
    else if (item && typeof item === "object") push(item.imageURL ?? item.url);
  };
  if (Array.isArray(app?.screenshotURLs)) app.screenshotURLs.forEach(push);
  const shots = app?.screenshots;
  if (Array.isArray(shots)) shots.forEach(fromItem);
  else if (shots && typeof shots === "object") {
    for (const list of Object.values(shots)) {
      if (Array.isArray(list)) list.forEach(fromItem);
    }
  }
  return urls;
}

// 截图双写：新格式 screenshots + 旧格式 screenshotURLs 同时给出，兼容各客户端。
function normalizedScreenshots(app) {
  const urls = screenshotURLsFrom(app);
  if (!urls.length) return {};
  let screenshots;
  const shots = app?.screenshots;
  if (shots && typeof shots === "object" && !Array.isArray(shots)) {
    screenshots = shots; // {iphone:[...], ipad:[...]} 原样保留
  } else if (
    Array.isArray(shots) &&
    shots.some((s) => s && typeof s === "object" && (s.width || s.height))
  ) {
    screenshots = shots
      .filter((s) => s && typeof s === "object" && (s.imageURL ?? s.url))
      .map((s) => {
        const out = { imageURL: s.imageURL ?? s.url };
        if (s.width) out.width = s.width;
        if (s.height) out.height = s.height;
        return out;
      });
  } else {
    screenshots = urls.map((imageURL) => ({ imageURL }));
  }
  return { screenshots, screenshotURLs: urls };
}

// 从 github.com / raw.githubusercontent.com URL 提取 owner/repo（小写键）。
function repoKeyFromURL(url) {
  const m = String(url ?? "").match(
    /(?:github\.com|raw\.githubusercontent\.com)\/([^/\s]+)\/([^/\s#?]+)/i,
  );
  if (!m) return null;
  let key = `${m[1]}/${m[2].replace(/\.git$/i, "")}`.toLowerCase();
  if (["issuperman/altbridge", "isupxb/altbridge", "iluxb/altbridge"].includes(key))
    key = ALTBRIDGE_REPO; // 旧用户名/旧仓库名别名
  return key;
}

// AltBridge 仓库改名后的旧字符串修正（图标/描述/开发者名）。
function fixRenamed(value, repoFull) {
  if (typeof value !== "string" || repoFull.toLowerCase() !== ALTBRIDGE_REPO) return value;
  return value
    .replaceAll("isSuperman/AltBridge", "iLuxb/Alxa")
    .replaceAll("iLuxb/AltBridge", "iLuxb/Alxa")
    .replaceAll("raw.githubusercontent.com/isSuperman/", "raw.githubusercontent.com/iLuxb/")
    .replaceAll("AltBridge.ipa", "Alxa.ipa")
    .replaceAll("AltBridge", "Alxa");
}

async function fetchJSON(url, { github = false } = {}) {
  const headers = {
    Accept: github ? "application/vnd.github+json" : "application/json",
    "User-Agent": "Alxa-source-builder",
  };
  if (github) {
    headers["X-GitHub-Api-Version"] = "2022-11-28";
    if (GITHUB_TOKEN) headers.Authorization = `Bearer ${GITHUB_TOKEN}`;
  }
  let lastError;
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      const res = await fetch(url, { headers, signal: AbortSignal.timeout(30_000) });
      if (res.ok) return await res.json();
      const rateLimited =
        (res.status === 403 || res.status === 429) &&
        res.headers.get("x-ratelimit-remaining") === "0";
      const err = new Error(`HTTP ${res.status} ${url}`);
      if (rateLimited) {
        const reset = Number(res.headers.get("x-ratelimit-reset"));
        err.message += reset
          ? `（GitHub 限额已用完，重置于 ${new Date(reset * 1000).toISOString()}）`
          : "（GitHub 限额已用完）";
        throw err;
      }
      if (res.status < 500) throw err; // 4xx 不重试
      lastError = err;
    } catch (err) {
      if (/^HTTP 4/.test(err.message)) throw err;
      lastError = err;
    }
    if (attempt < 3) await sleep(attempt * 1000);
  }
  throw lastError;
}

// ---------- 版本构建 ----------

function parseVersion(tag) {
  const m = String(tag ?? "").match(/(\d+(?:\.\d+){1,3})/);
  if (m) return m[1];
  return String(tag ?? "").trim().replace(/^v/i, "") || "1.0";
}

function parseBuildVersion(tag, oldVersion) {
  const s = String(tag ?? "");
  const m =
    s.match(/build[-_. ]?(\d+)/i) ?? s.match(/\+(\d+)$/) ?? s.match(/-b(\d+)$/i);
  if (m) return m[1];
  if (oldVersion?.buildVersion) return String(oldVersion.buildVersion);
  return "1";
}

function pickIpaAsset(assets, repoName) {
  const ipas = (assets ?? []).filter((a) => /\.ipa$/i.test(a?.name ?? ""));
  if (!ipas.length) return null;
  const norm = (s) => String(s).toLowerCase().replace(/[^a-z0-9]/g, "");
  const repoNorm = norm(repoName);
  const score = (a) => {
    const name = a.name.toLowerCase();
    let s = 0;
    if (repoNorm && norm(name).includes(repoNorm)) s += 10;
    if (/standard/.test(name)) s += 2;
    if (/unsigned/.test(name)) s += 1;
    if (/(^|[-_.])ios([-_.]|$)/.test(name)) s += 1;
    if (/tunnel|debug|simulator|macos|tvos|watchos/.test(name)) s -= 8;
    return s;
  };
  return [...ipas].sort(
    (a, b) => score(b) - score(a) || (b.size ?? 0) - (a.size ?? 0),
  )[0];
}

function buildVersions(releases, repoName, oldApp) {
  const oldByVersion = new Map();
  const oldByDownload = new Map();
  for (const v of oldApp?.versions ?? []) {
    if (v?.version && !oldByVersion.has(String(v.version))) {
      oldByVersion.set(String(v.version), v);
    }
    if (v?.downloadURL) oldByDownload.set(v.downloadURL, v);
  }
  const latestOld = oldApp?.versions?.[0];

  const versions = [];
  const seen = new Set();
  for (const release of releases ?? []) {
    if (release?.draft || release?.prerelease) continue;
    const asset = pickIpaAsset(release.assets, repoName);
    if (!asset?.browser_download_url) continue;
    const version = parseVersion(release.tag_name);
    const oldSame =
      oldByDownload.get(asset.browser_download_url) ?? oldByVersion.get(version);
    const buildVersion = parseBuildVersion(release.tag_name, oldSame);
    const dedupeKey = `${version}+${buildVersion}+${asset.browser_download_url}`;
    if (seen.has(dedupeKey)) continue;
    seen.add(dedupeKey);

    const entry = {
      version,
      buildVersion,
      date: release.published_at ?? release.created_at ?? oldSame?.date,
      downloadURL: asset.browser_download_url,
      size: asset.size ?? oldSame?.size ?? 0,
    };
    const sha256 =
      typeof asset.digest === "string" && asset.digest.startsWith("sha256:")
        ? asset.digest.slice("sha256:".length)
        : oldSame?.sha256;
    if (sha256) entry.sha256 = sha256;
    const minOSVersion = oldSame?.minOSVersion ?? latestOld?.minOSVersion;
    if (minOSVersion) entry.minOSVersion = minOSVersion;
    if (oldSame?.marketingVersion) entry.marketingVersion = oldSame.marketingVersion;
    entry.localizedDescription =
      truncate(release.body, VERSION_DESC_MAX) ||
      oldSame?.localizedDescription ||
      release.name ||
      version;
    entry.beta = false;
    versions.push(entry);
  }
  return versions;
}

// 旧格式顶层字段镜像最新版本，兼容只认旧字段的客户端。
function legacyFields(versions) {
  const latest = versions[0];
  if (!latest) return {};
  return {
    version: latest.version,
    versionDate: latest.date,
    versionDescription: latest.localizedDescription,
    downloadURL: latest.downloadURL,
    size: latest.size,
  };
}

// ---------- 图标解析 ----------
// 与客户端 ABLocalSource 同一套评分（docker 版 icon.mjs pickTreeIcon 演进，
// 踩坑见 altbridge-docker/docs/development-notes.md 图标策略）：
// 硬排除 .icon/Assets 图层、imageset、badge/screenshot、Pods/依赖/
// appex·app·framework·bundle、Widget/Extension/Action 扩展、mac 目录、
// Design/icons；.icon 存在时成品预览 PNG 优先（helix appiconset 只有
// 灰色版）；精确 AppIcon.appiconset > 其它 appiconset > 散装；
// grey 强扣分、备选集扣分、dark/tinted 扣分、light 加分。
// appiconset 内以 Contents.json 声明为准（appearances/idiom/size）。
// 只有 .icon 分层（HotCards）时合成 PNG 到仓库 icons/ 托管。

const BAD_ICON_DIRS = new Set([
  "pods", "dependencies", "base64", "altserver", "altbackup", "altdaemon",
  "altjit", "alttests", "fileicons", "preview content",
]);

function iconPixelSize(name) {
  const scaleMatch = name.match(/@([23])x/);
  if (scaleMatch) {
    const prefix = name.slice(0, scaleMatch.index);
    const baseMatch = prefix.match(/(\d+(?:\.\d+)?)$/);
    const base = baseMatch ? parseFloat(baseMatch[1]) : 0;
    return Math.round((base >= 20 ? base : 60) * Number(scaleMatch[1]));
  }
  const known = [1024, 512, 256, 180, 167, 152, 120, 87, 80, 76, 60, 58, 40, 29, 20];
  let best = 0;
  for (const m of name.matchAll(/\d+/g)) {
    const n = Number(m[0]);
    if (known.includes(n)) best = Math.max(best, n);
  }
  return best;
}

function iconScore(path, fileSize, hasIconComposer, repoName) {
  const lower = path.toLowerCase();
  const name = lower.split("/").pop();
  const parts = lower.split("/");
  if (lower.includes(".icon/")) return -9999;
  if (lower.includes(".imageset/")) return -9999;
  if (name.includes("badge") || name.includes("screenshot")) return -9999;
  for (const part of parts) {
    if (BAD_ICON_DIRS.has(part)) return -9999;
    if (/\.(appex|app|framework|bundle)$/.test(part)) return -9999;
    if (/(widget|extension|saveaction|actionextension)$/.test(part)) return -9999;
  }
  if (lower.includes("design/icons/")) return -9999;

  const setName = parts.find((p) => p.endsWith(".appiconset")) ?? null;
  const inAppIconSet = Boolean(setName);
  const isPreview = parts.length <= 3 &&
    (name === "icon.png" || name === "icon.jpg" ||
     name.startsWith("previewicon") || name.startsWith("app-icon") ||
     name.startsWith("app_icon"));
  if (!inAppIconSet && !isPreview && !name.includes("icon")) return -9999;

  let score = 0;
  if (hasIconComposer && isPreview) score += 600;
  else if (setName === "appicon.appiconset") score += 400;
  else if (inAppIconSet) score += 250;
  else if (isPreview) score += 180;
  else score += 120;
  if (name.includes("appicon") || name.includes("icon-1024") ||
      name.includes("icon1024")) score += 40;
  if (setName && setName !== "appicon.appiconset") {
    if (setName.includes("grey") || setName.includes("gray")) score -= 500;
    else if (setName.startsWith("appicon-") || setName.startsWith("appiconflat") ||
             setName.includes("alternate") || setName.includes("darkonly") ||
             setName.includes("lightonly")) score -= 250;
  }
  if (lower.includes("grey") || lower.includes("gray")) score -= 500;
  for (const part of parts) {
    if (part.endsWith("mac") || part.includes("macos")) score -= 250;
  }
  if (/dark|tinted|night/.test(name)) score -= 200;
  if (/light|primary/.test(name)) score += 60;
  if (/ \d+\.(png|jpe?g)$/.test(name)) score -= 300;
  if (repoName && parts.includes(repoName.toLowerCase())) score += 80;
  score -= (parts.length - 1) * 6;
  const size = iconPixelSize(name);
  score += size >= 1024 ? 60 : size >= 512 ? 50 : size >= 256 ? 42
    : size >= 180 ? 36 : size >= 120 ? 28 : size > 0 ? 14
    : inAppIconSet ? 30 : 15;
  const kb = (fileSize ?? 0) / 1024;
  if (kb > 0 && kb < 4) score -= 40;
  else if (kb >= 20 && kb <= 400) score += 10;
  return score;
}

function rawURL(repoFull, branch, filePath) {
  const safe = filePath.split("/").map(encodeURIComponent).join("/");
  return `https://raw.githubusercontent.com/${repoFull}/${encodeURIComponent(branch)}/${safe}`;
}

// Contents.json 声明优先：idiom universal/iphone/ios-marketing、
// 无 appearance 或 light、size×scale 最大（1024 优先）。
function declaredIconFilename(contents) {
  let best = null;
  let bestScore = -1;
  for (const item of contents?.images ?? []) {
    const filename = item?.filename;
    if (!filename) continue;
    const idiom = String(item.idiom ?? "").toLowerCase();
    if (idiom && !["universal", "iphone", "ios-marketing"].includes(idiom)) continue;
    let score = 0;
    for (const ap of item.appearances ?? []) {
      const value = String(ap?.value ?? "").toLowerCase();
      if (value === "dark" || value === "tinted") score -= 1000;
      else if (value === "light") score += 50;
    }
    const points = parseFloat(item.size) || 0;
    const scale = parseFloat(item.scale) || 1;
    score += points * scale;
    if (idiom === "ios-marketing") score += 2000;
    if (score > bestScore) { bestScore = score; best = filename; }
  }
  return bestScore > -500 ? best : null;
}

// ---- .icon 合成（移植 docker iconcomposer.mjs）----
function parseIconColor(str) {
  const s = String(str ?? "").trim();
  const i = s.indexOf(":");
  if (i < 0) return s || "#000";
  const space = s.slice(0, i);
  const nums = s.slice(i + 1).split(",").map((x) => parseFloat(x));
  let r, g, b, a = 1;
  if (space === "extended-gray" && nums.length >= 1) {
    r = g = b = nums[0];
    if (nums.length > 1) a = nums[1];
  } else if (nums.length >= 3) {
    [r, g, b] = nums;
    if (nums.length > 3) a = nums[3];
  } else return "#000";
  const byte = (v) => Math.max(0, Math.min(255, Math.round(v * 255)));
  return `rgba(${byte(r)},${byte(g)},${byte(b)},${a})`;
}

function buildComposedSvg(iconJson, dataURIByName) {
  const size = 1024;
  const fill = iconJson.fill ?? {};
  let bg = "";
  const gradient = fill["linear-gradient"];
  if (Array.isArray(gradient) && gradient.length >= 2) {
    const o = fill.orientation ?? {};
    const sx = o.start?.x ?? 0.5, sy = o.start?.y ?? 0;
    const ex = o.stop?.x ?? 0.5, ey = o.stop?.y ?? 1;
    const stops = gradient.map((c, i) =>
      `<stop offset="${gradient.length > 1 ? i / (gradient.length - 1) : 0}" stop-color="${parseIconColor(c)}"/>`).join("");
    bg = `<defs><linearGradient id="bg" x1="${sx}" y1="${sy}" x2="${ex}" y2="${ey}">${stops}</linearGradient></defs>` +
      `<rect width="${size}" height="${size}" fill="url(#bg)"/>`;
  } else if (fill.solid) {
    bg = `<rect width="${size}" height="${size}" fill="${parseIconColor(fill.solid)}"/>`;
  }
  const layers = [];
  // Icon Composer groups 第一组在最上层，绘制时逆序（后画在上）
  for (const group of [...(iconJson.groups ?? [])].reverse()) {
    for (const layer of [...(group.layers ?? [])].reverse()) {
      const uri = dataURIByName[layer["image-name"]];
      if (!uri) continue;
      const pos = layer.position ?? {};
      const scale = typeof pos.scale === "number" ? pos.scale : 1;
      const tr = pos["translation-in-points"] ?? [0, 0];
      const opacity = typeof layer.opacity === "number" ? layer.opacity : 1;
      layers.push(`<g opacity="${opacity}" transform="translate(${size / 2 + (tr[0] ?? 0)} ${size / 2 + (tr[1] ?? 0)}) scale(${scale}) translate(${-size / 2} ${-size / 2})"><image x="0" y="0" width="${size}" height="${size}" href="${uri}"/></g>`);
    }
  }
  if (!layers.length) return null;
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 ${size} ${size}">${bg}${layers.join("")}</svg>`;
}

async function renderSvgToPng(svg) {
  const { spawn } = await import("node:child_process");
  return await new Promise((resolve) => {
    const p = spawn("rsvg-convert", ["-w", "1024", "-f", "png"]);
    const chunks = [];
    p.stdout.on("data", (d) => chunks.push(d));
    p.on("error", () => resolve(null)); // 没装 librsvg 时回退旧图标
    p.on("close", (code) =>
      resolve(code === 0 && chunks.length ? Buffer.concat(chunks) : null));
    p.stdin.end(svg);
  });
}

async function fetchRawBuffer(url) {
  const headers = { "User-Agent": "Alxa-source-builder" };
  if (GITHUB_TOKEN) headers.Authorization = `Bearer ${GITHUB_TOKEN}`;
  const res = await fetch(url, { headers, signal: AbortSignal.timeout(20_000) });
  if (!res.ok) throw new Error(`HTTP ${res.status} ${url}`);
  return Buffer.from(await res.arrayBuffer());
}

// 只有 .icon 分层时合成 PNG 写到仓库 icons/<owner>-<repo>.png 并托管引用。
async function composeIconToRepo(repoFull, branch, iconDir) {
  const iconJson = JSON.parse(
    (await fetchRawBuffer(rawURL(repoFull, branch, `${iconDir}/icon.json`))).toString("utf8"));
  const names = new Set();
  for (const group of iconJson.groups ?? [])
    for (const layer of group.layers ?? [])
      if (layer["image-name"]) names.add(layer["image-name"]);
  const dataURIByName = {};
  for (const name of names) {
    try {
      const buf = await fetchRawBuffer(
        rawURL(repoFull, branch, `${iconDir}/Assets/${name}`));
      const mime = name.toLowerCase().endsWith(".svg") ? "image/svg+xml" : "image/png";
      dataURIByName[name] = `data:${mime};base64,${buf.toString("base64")}`;
    } catch { /* 单个图层缺失不影响整体 */ }
  }
  const svg = buildComposedSvg(iconJson, dataURIByName);
  if (!svg) return null;
  const png = await renderSvgToPng(svg);
  if (!png) return null;
  const fileName = `${repoFull.toLowerCase().replace(/[^a-z0-9]+/g, "-")}.png`;
  const iconsDir = path.join(rootDir, "icons");
  await mkdir(iconsDir, { recursive: true });
  const filePath = path.join(iconsDir, fileName);
  // 内容没变不重写，避免无谓 commit
  const existing = existsSync(filePath) ? await readFile(filePath) : null;
  if (!existing || !existing.equals(png)) await writeFile(filePath, png);
  return `https://raw.githubusercontent.com/iLuxb/Alxa/main/icons/${fileName}`;
}

// 每仓图标解析：拉 tree 评分选图；失败返回 null（调用方保留旧 iconURL）。
async function resolveRepoIcon(repoFull, branch, repoName) {
  const treeData = await fetchJSON(
    `https://api.github.com/repos/${repoFull}/git/trees/${encodeURIComponent(branch)}?recursive=1`,
    { github: true });
  const tree = Array.isArray(treeData?.tree) ? treeData.tree : [];
  if (!tree.length) return null;
  const iconJsonEntry = tree.find((t) => /\.icon\/icon\.json$/i.test(t.path ?? ""));
  const hasIconComposer = Boolean(iconJsonEntry);
  const treePaths = new Set(tree.map((t) => t.path));
  let best = null;
  let bestScore = -9999;
  for (const t of tree) {
    if (t.type !== "blob" || !/\.(png|jpe?g)$/i.test(t.path ?? "")) continue;
    const score = iconScore(t.path, t.size, hasIconComposer, repoName);
    if (score > bestScore) { bestScore = score; best = t.path; }
  }
  if (best && bestScore > 0) {
    const setMatch = best.match(/^(.*\.appiconset)\//i);
    if (setMatch) {
      try {
        const contents = JSON.parse((await fetchRawBuffer(
          rawURL(repoFull, branch, `${setMatch[1]}/Contents.json`))).toString("utf8"));
        const declared = declaredIconFilename(contents);
        const declaredPath = declared ? `${setMatch[1]}/${declared}` : null;
        if (declaredPath && treePaths.has(declaredPath)) best = declaredPath;
      } catch { /* Contents 读不到就用评分结果 */ }
    }
    return rawURL(repoFull, branch, best);
  }
  if (iconJsonEntry) {
    const iconDir = iconJsonEntry.path.replace(/\/icon\.json$/i, "");
    return await composeIconToRepo(repoFull, branch, iconDir);
  }
  return null;
}

// ---------- 应用条目 ----------

async function buildRepoApp(repoFull, oldApp, config) {
  const [owner, repoName] = repoFull.split("/");
  const api = `https://api.github.com/repos/${owner}/${repoName}`;
  const repo = await fetchJSON(api, { github: true });
  const releases = await fetchJSON(`${api}/releases?per_page=30`, { github: true });
  let versions = buildVersions(releases, repoName, oldApp);
  if (repoFull.toLowerCase() === ALTBRIDGE_REPO) {
    versions = pinAltBridgeVersions(versions);
  }
  if (!versions.length) throw new Error("没有带 .ipa 的正式版 Release");

  // 图标每轮重新解析（旧 iconURL 可能是头像/灰版/图层误选），失败才保留旧值
  let resolvedIcon = null;
  try {
    resolvedIcon = await resolveRepoIcon(
      repoFull, repo.default_branch || "main", repoName);
  } catch (err) {
    console.warn(`警告：${repoFull} 图标解析失败（${err.message}），保留旧图标`);
  }
  const description = String(repo.description ?? "").trim();
  const name = fixRenamed(oldApp?.name, repoFull) || repo.name || repoName;
  const developerName =
    repoFull.toLowerCase() === ALTBRIDGE_REPO && oldApp?.developerName === "isSuperman"
      ? "iLuxb"
      : oldApp?.developerName || repo.owner?.login || owner;
  const subtitle =
    fixRenamed(oldApp?.subtitle, repoFull) ||
    truncate(description, 80) ||
    `${name} · by ${developerName}`;
  const localizedDescription =
    fixRenamed(oldApp?.localizedDescription, repoFull) ||
    (description
      ? `${description}\n\n来源：https://github.com/${repoFull}`
      : `来源：https://github.com/${repoFull}`);

  return {
    name,
    bundleIdentifier:
      oldApp?.bundleIdentifier ||
      `local.${owner}-${repoName}`.toLowerCase().replace(/[^a-z0-9.-]/g, "-"),
    developerName,
    subtitle,
    localizedDescription,
    iconURL:
      resolvedIcon ||
      fixRenamed(oldApp?.iconURL, repoFull) || repo.owner?.avatar_url || config.iconURL,
    tintColor: normalizeTint(oldApp?.tintColor, normalizeTint(config.tintColor)),
    category: normalizeCategory(oldApp?.category, "developer"),
    ...normalizedScreenshots(oldApp),
    versions,
    appPermissions: normalizePermissions(oldApp?.appPermissions),
    sourceURL: `https://github.com/${repoFull}`,
    ...legacyFields(versions),
  };
}

// 失败时保留旧条目，仅做字段规范化与仓库改名修正。
function retainedRepoApp(oldApp, repoFull) {
  const app = structuredClone(oldApp);
  app.category = normalizeCategory(app.category, "developer");
  app.tintColor = normalizeTint(app.tintColor);
  Object.assign(app, normalizedScreenshots(app));
  app.appPermissions = normalizePermissions(app.appPermissions);
  app.sourceURL = `https://github.com/${repoFull}`;
  app.iconURL = fixRenamed(app.iconURL, repoFull);
  app.localizedDescription = fixRenamed(app.localizedDescription, repoFull);
  if (repoFull.toLowerCase() === ALTBRIDGE_REPO) {
    if (app.developerName === "isSuperman") app.developerName = "iLuxb";
    // 保留旧条目时同样换永久链接，避免指向已被删除的旧 Release。
    app.versions = pinAltBridgeVersions(app.versions);
    Object.assign(app, legacyFields(app.versions));
  }
  return app;
}

function normalizeCuratedApp(feedApp, sourceURL) {
  const app = structuredClone(feedApp);
  app.category = normalizeCategory(app.category, "other");
  app.tintColor = normalizeTint(app.tintColor);
  Object.assign(app, normalizedScreenshots(app));
  app.appPermissions = normalizePermissions(app.appPermissions);
  if (!Array.isArray(app.versions) || !app.versions.length) {
    if (app.version && app.downloadURL) {
      app.versions = [
        {
          version: String(app.version),
          buildVersion: String(app.buildVersion ?? "1"),
          date: app.versionDate,
          downloadURL: app.downloadURL,
          size: app.size ?? 0,
          ...(app.sha256 ? { sha256: app.sha256 } : {}),
          ...(app.minOSVersion ? { minOSVersion: app.minOSVersion } : {}),
          localizedDescription: app.versionDescription ?? app.localizedDescription ?? "",
          beta: false,
        },
      ];
    } else {
      app.versions = [];
    }
  }
  // 旧格式字段缺失时用最新版本补齐。
  for (const [k, v] of Object.entries(legacyFields(app.versions))) {
    if (app[k] === undefined) app[k] = v;
  }
  app.sourceURL = sourceURL;
  return app;
}

async function buildCuratedApp(item, oldApp) {
  const feed = await fetchJSON(item.sourceURL);
  const found = (feed?.apps ?? []).find(
    (a) => a?.bundleIdentifier === item.bundleIdentifier,
  );
  if (!found) throw new Error(`feed 中找不到 ${item.bundleIdentifier}`);
  return normalizeCuratedApp(found, item.sourceURL);
}

// ---------- 主流程 ----------

async function readJSON(file, { required = true } = {}) {
  if (!existsSync(file)) {
    if (required) throw new Error(`文件不存在：${file}`);
    return null;
  }
  return JSON.parse(await readFile(file, "utf8"));
}

async function main() {
  const config = await readJSON(configPath);
  const existingText = existsSync(sourcePath) ? await readFile(sourcePath, "utf8") : "";
  const existing = existingText ? JSON.parse(existingText) : { apps: [] };
  const oldApps = Array.isArray(existing.apps) ? existing.apps : [];

  const oldByRepo = new Map();
  const oldByBundle = new Map();
  for (const app of oldApps) {
    if (app?.bundleIdentifier && !oldByBundle.has(app.bundleIdentifier)) {
      oldByBundle.set(app.bundleIdentifier, app);
    }
    const keys = new Set([
      repoKeyFromURL(app?.sourceURL),
      repoKeyFromURL(app?.versions?.[0]?.downloadURL),
      repoKeyFromURL(app?.downloadURL),
    ]);
    for (const key of keys) {
      if (key && !oldByRepo.has(key)) oldByRepo.set(key, app);
    }
  }

  const repos = [];
  const seenRepos = new Set();
  for (const raw of config.repos ?? []) {
    let repoFull = String(raw).trim().replace(/^https:\/\/github\.com\//i, "");
    // 旧用户名归一：手机发布可能把 issuperman/altbridge 写回清单，
    // 入口统一成 iLuxb/AltBridge，永久链接等修正才不会被绕过
    if (["issuperman/altbridge", "isupxb/altbridge", "iluxb/altbridge", ALTBRIDGE_REPO].includes(repoFull.toLowerCase()))
      repoFull = "iLuxb/Alxa";
    if (!/^[^/\s]+\/[^/\s]+$/.test(repoFull)) {
      console.warn(`警告：跳过不合法的仓库条目 ${JSON.stringify(raw)}`);
      continue;
    }
    const key = repoFull.toLowerCase();
    if (seenRepos.has(key)) continue;
    seenRepos.add(key);
    repos.push(repoFull);
  }
  const curated = (config.curated ?? []).filter(
    (c) => c?.sourceURL && c?.bundleIdentifier,
  );

  const apps = [];
  let retained = 0;
  for (const repoFull of repos) {
    const oldApp = oldByRepo.get(repoFull.toLowerCase());
    try {
      apps.push(await buildRepoApp(repoFull, oldApp, config));
      console.log(`ok ${repoFull}`);
    } catch (err) {
      if (oldApp) {
        retained++;
        console.warn(`警告：${repoFull} 拉取失败（${err.message}），保留旧条目`);
        apps.push(retainedRepoApp(oldApp, repoFull));
      } else {
        console.warn(`警告：${repoFull} 拉取失败（${err.message}），且无旧条目可保留`);
      }
    }
  }
  for (const item of curated) {
    const oldApp = oldByBundle.get(item.bundleIdentifier);
    try {
      apps.push(await buildCuratedApp(item, oldApp));
      console.log(`ok curated ${item.bundleIdentifier}`);
    } catch (err) {
      if (oldApp) {
        retained++;
        console.warn(
          `警告：精选 ${item.bundleIdentifier} 拉取失败（${err.message}），保留旧条目`,
        );
        apps.push(normalizeCuratedApp(oldApp, item.sourceURL));
      } else {
        console.warn(
          `警告：精选 ${item.bundleIdentifier} 拉取失败（${err.message}），且无旧条目可保留`,
        );
      }
    }
  }

  // Alxa 置顶（其余保持 config 顺序）。
  const altIndex = apps.findIndex(
    (a) => repoKeyFromURL(a.sourceURL) === ALTBRIDGE_REPO || a.name === "Alxa" || a.name === "AltBridge",
  );
  if (altIndex > 0) apps.unshift(apps.splice(altIndex, 1)[0]);

  // 安全闸门：Alxa 缺失或应用数缩水过多，整轮放弃、不写文件。
  if (altIndex < 0) {
    console.error("错误：Alxa 缺失，放弃本轮更新，不写文件");
    process.exit(1);
  }
  if (repoKeyFromURL(apps[0]?.sourceURL) !== ALTBRIDGE_REPO && apps[0]?.name !== "Alxa" && apps[0]?.name !== "AltBridge") {
    console.error("错误：Alxa 未置顶，放弃本轮更新，不写文件");
    process.exit(1);
  }
  if (apps.length < repos.length * 0.8) {
    console.error(
      `错误：应用数 ${apps.length} < 仓库数 ${repos.length} 的 80%，放弃本轮更新，不写文件`,
    );
    process.exit(1);
  }

  const latestDate = (app) =>
    Date.parse(app.versions?.[0]?.date ?? app.versionDate ?? "") || 0;
  const featuredApps = [
    apps[0].bundleIdentifier,
    ...apps
      .slice(1)
      .sort((a, b) => latestDate(b) - latestDate(a))
      .map((a) => a.bundleIdentifier)
      .filter((id) => id && id !== apps[0].bundleIdentifier)
      .slice(0, 4),
  ];

  const output = {
    name: config.name,
    identifier: config.identifier,
    subtitle: config.subtitle,
    description: config.description,
    iconURL: config.iconURL,
    headerURL: config.headerURL,
    website: OFFICIAL_WEBSITE,
    tintColor: normalizeTint(config.tintColor),
    featuredApps,
    apps,
    news: Array.isArray(config.news) ? config.news : [],
  };

  // 全文清洗旧用户名：精选引用拉的是线上 feed、config 字段也可能残留
  // isSuperman 字样，逐字段修正容易漏，序列化后统一归一。
  const text =
    (JSON.stringify(output, null, 2) + "\n")
      .replaceAll("isSuperman/AltBridge", "iLuxb/Alxa")
      .replaceAll("iLuxb/AltBridge", "iLuxb/Alxa")
      .replaceAll("raw.githubusercontent.com/isSuperman/", "raw.githubusercontent.com/iLuxb/");
  const summary = `应用 ${apps.length} 个（仓库 ${repos.length} + 精选 ${curated.length}，保留旧条目 ${retained}）`;
  if (text === existingText && outPath === sourcePath) {
    console.log(`unchanged：${summary}`);
    return;
  }
  await mkdir(path.dirname(outPath), { recursive: true });
  await writeFile(outPath, text);
  console.log(`wrote ${outPath}：${summary}`);
}

main().catch((err) => {
  console.error(`错误：${err.message}`);
  process.exit(1);
});
