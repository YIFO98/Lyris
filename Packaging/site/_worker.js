// Cloudflare Pages Advanced Mode Worker for https://lyris.duyifo.com
// Handles only `/api/*` (via `_routes.json`) so static downloads (`index.html`,
// `latest.json`, `Lyris-*.zip`, `translations-pack-v2.json`) stay 100% on the
// unlimited free static CDN without consuming Worker request quota.
//
// Environment variables (optional until one-click gateway is enabled in Cloudflare):
//   GITHUB_CONTRIB_TOKEN  - Fine-grained GitHub PAT scoped ONLY to YIFO98/Lyris-Translations
//                           (Contents: Read & Write, Pull requests: Read & Write)
//   TURNSTILE_SITE_KEY    - Optional Cloudflare Turnstile public site key
//   TURNSTILE_SECRET_KEY  - Optional Cloudflare Turnstile secret key (enables human check)
//   CONTRIB_REPO          - Optional override (default: "YIFO98/Lyris-Translations")

const MAX_PAYLOAD_BYTES = 1_000_000;
const MAX_ENTRIES = 250;
const MAX_LINES_PER_SONG = 400;
const RATE_LIMIT_PER_HOUR = 3;
const HASHED_KEY_RE = /^h1:[0-9a-f]{16}$/;
const FINGERPRINT_RE = /^[A-Za-z0-9_-]{8,64}$/;
const VALID_STYLES = new Set(["literal", "natural", "poetic"]);
const ROLLING_BRANCH = "community-contributions";
const PACK_PATH = "translations-pack-v2.json";

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (!url.pathname.startsWith("/api/")) {
      return env.ASSETS.fetch(request);
    }

    if (url.pathname === "/api/contribute/config" && request.method === "GET") {
      return jsonResponse({
        ok: true,
        enabled: Boolean(env.GITHUB_CONTRIB_TOKEN),
        turnstileSiteKey: env.TURNSTILE_SITE_KEY || null,
        maxEntries: MAX_ENTRIES,
        maxBytes: MAX_PAYLOAD_BYTES,
      });
    }

    if (url.pathname === "/api/contribute" && request.method === "POST") {
      // The native app sends no Origin; the portal page sends our own. Any
      // other site would be spending its visitors' IPs on our rate limit.
      const origin = request.headers.get("Origin");
      if (origin && origin !== url.origin) {
        return jsonResponse({ ok: false, message: "Cross-site submissions are not accepted." }, 403);
      }
      return handleContribute(request, url, env, ctx);
    }

    return jsonResponse({ ok: false, message: "Not Found" }, 404);
  },
};

async function handleContribute(request, url, env, ctx) {
  if (!env.GITHUB_CONTRIB_TOKEN) {
    return jsonResponse(
      {
        ok: false,
        status: "gateway_not_configured",
        message: "一键投稿网关尚未在服务端配置仓库令牌，请先导出增量包到开源仓库提交。",
      },
      501
    );
  }

  const contentLength = Number(request.headers.get("content-length") || "0");
  if (contentLength > MAX_PAYLOAD_BYTES) {
    return jsonResponse({ ok: false, message: "词包体积超出 1 MB 安全上限。" }, 413);
  }

  const clientIP = request.headers.get("CF-Connecting-IP") || "local";
  const portalURL = `${url.origin}/contribute.html`;

  if (env.TURNSTILE_SECRET_KEY) {
    const token =
      request.headers.get("X-Turnstile-Token") ||
      url.searchParams.get("turnstile_token") ||
      "";
    if (!token) {
      return jsonResponse(
        {
          ok: false,
          status: "turnstile_required",
          portalURL,
          message: "请通过网页人机验证后完成投稿。",
        },
        428
      );
    }
    const verified = await verifyTurnstile(env.TURNSTILE_SECRET_KEY, token, clientIP);
    if (!verified) {
      return jsonResponse(
        {
          ok: false,
          status: "turnstile_failed",
          portalURL,
          message: "人机验证未通过或已过期，请刷新页面重试。",
        },
        403
      );
    }
  }

  const rawBuffer = await request.arrayBuffer();
  if (rawBuffer.byteLength === 0 || rawBuffer.byteLength > MAX_PAYLOAD_BYTES) {
    return jsonResponse({ ok: false, message: "投稿内容为空或超出 1 MB 限制。" }, 413);
  }

  let parsed;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(rawBuffer));
  } catch {
    return jsonResponse({ ok: false, message: "无效的 UTF-8 JSON 文件。" }, 400);
  }

  const validation = validateAndCleanPack(parsed);
  if (!validation.ok) {
    return jsonResponse({ ok: false, message: validation.error }, 400);
  }

  const limited = await isRateLimited(clientIP);
  if (limited) {
    return jsonResponse(
      {
        ok: false,
        status: "rate_limited",
        message: "同一网络每小时最多提交 3 次投稿，请稍后再试。",
      },
      429
    );
  }

  const repo = env.CONTRIB_REPO || "YIFO98/Lyris-Translations";
  try {
    const result = await upsertRollingContributionPR(repo, env.GITHUB_CONTRIB_TOKEN, validation.entries);
    if (result && result.addedCount > 0) {
      await recordRateLimitHit(clientIP, ctx);
    }
    return jsonResponse(result, 200);
  } catch (err) {
    const detail = sanitizeErrorDetail(err instanceof Error ? err.message : String(err));
    return jsonResponse(
      {
        ok: false,
        status: "upstream_error",
        message: `写入待审队列失败：${detail}`,
      },
      500
    );
  }
}

export function validateAndCleanPack(pack) {
  if (!pack || typeof pack !== "object" || Array.isArray(pack)) {
    return { ok: false, error: "词包顶层必须是 JSON 对象。" };
  }
  if (pack.formatVersion !== 2) {
    return { ok: false, error: "仅接受 formatVersion = 2 的纯哈希脱敏词包（禁止包含歌词原句）。" };
  }
  if (!Array.isArray(pack.entries) || pack.entries.length === 0) {
    return { ok: false, error: "词包 entries 为空。" };
  }
  if (pack.entries.length > MAX_ENTRIES) {
    return { ok: false, error: `单次最多提交 ${MAX_ENTRIES} 首新译文。` };
  }

  const cleaned = [];
  for (let i = 0; i < pack.entries.length; i++) {
    const item = pack.entries[i];
    if (!item || typeof item !== "object" || Array.isArray(item)) {
      return { ok: false, error: `第 ${i + 1} 条记录格式无效。` };
    }
    const fingerprint = trimStr(item.fingerprint);
    const targetLanguage = trimStr(item.targetLanguage);
    const lyricsKey = trimStr(item.lyricsKey);
    if (!fingerprint || !FINGERPRINT_RE.test(fingerprint)) {
      return { ok: false, error: `第 ${i + 1} 条记录缺少合法的 fingerprint。` };
    }
    if (!targetLanguage || targetLanguage.length > 32) {
      return { ok: false, error: `第 ${i + 1} 条记录 targetLanguage 无效。` };
    }
    if (!lyricsKey || lyricsKey.length > 320) {
      return { ok: false, error: `第 ${i + 1} 条记录 lyricsKey 无效。` };
    }
    const title = trimStr(item.title);
    const artist = trimStr(item.artist);
    if ((title && title.length > 240) || (artist && artist.length > 240)) {
      return { ok: false, error: `第 ${i + 1} 条记录歌名或歌手过长。` };
    }
    const rawStyle = trimStr(item.style);
    const style = VALID_STYLES.has(rawStyle) ? rawStyle : "natural";

    const rawTrans = item.translations;
    if (!rawTrans || typeof rawTrans !== "object" || Array.isArray(rawTrans)) {
      return { ok: false, error: `第 ${i + 1} 条记录缺少 translations 字典。` };
    }
    const keys = Object.keys(rawTrans).sort();
    if (keys.length === 0 || keys.length > MAX_LINES_PER_SONG) {
      return { ok: false, error: `第 ${i + 1} 条记录译文句数超出合理范围。` };
    }
    const translations = {};
    for (const k of keys) {
      if (!HASHED_KEY_RE.test(k)) {
        return {
          ok: false,
          error: `第 ${i + 1} 条记录检测到未哈希的原句键（${k.slice(0, 12)}…），已拒绝接收。`,
        };
      }
      const val = trimStr(rawTrans[k]);
      if (!val || val.length > 600) {
        return { ok: false, error: `第 ${i + 1} 条记录存在空译文或超长行。` };
      }
      translations[k] = val;
    }

    const entry = {
      fingerprint,
      lyricsKey,
      style,
      targetLanguage,
      translations,
    };
    if (artist) entry.artist = artist;
    if (title) entry.title = title;
    cleaned.push(entry);
  }

  return { ok: true, entries: cleaned };
}

function trimStr(value) {
  return typeof value === "string" ? value.trim() : "";
}

async function verifyTurnstile(secret, token, ip) {
  const body = new URLSearchParams({
    secret,
    response: token,
    remoteip: ip,
  });
  const resp = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
    method: "POST",
    body,
  });
  if (!resp.ok) return false;
  const data = await resp.json();
  return Boolean(data && data.success);
}

function rateLimitKeyRequest(ip) {
  const hourBucket = Math.floor(Date.now() / 3_600_000);
  return new Request(`https://rate-limit.lyris.internal/${encodeURIComponent(ip)}/${hourBucket}`);
}

async function readRateLimitCount(ip) {
  if (typeof caches === "undefined" || !caches.default) return 0;
  const hit = await caches.default.match(rateLimitKeyRequest(ip));
  return hit ? Number(await hit.text()) || 0 : 0;
}

async function isRateLimited(ip) {
  if (typeof caches === "undefined" || !caches.default) return false;
  return (await readRateLimitCount(ip)) >= RATE_LIMIT_PER_HOUR;
}

async function recordRateLimitHit(ip, ctx) {
  if (typeof caches === "undefined" || !caches.default) return;
  const count = await readRateLimitCount(ip);
  const keyReq = rateLimitKeyRequest(ip);
  const nextResp = new Response(String(count + 1), {
    headers: { "Cache-Control": "public, max-age=3600" },
  });
  if (ctx && typeof ctx.waitUntil === "function") {
    ctx.waitUntil(caches.default.put(keyReq, nextResp));
  } else {
    await caches.default.put(keyReq, nextResp);
  }
}

function sanitizeErrorDetail(raw) {
  const cleaned = String(raw || "unknown error")
    .replace(/(?:gh[pou]_|github_pat_|Bearer\s+)[A-Za-z0-9._-]+/gi, "[redacted]")
    .replace(/\s+/g, " ")
    .trim();
  return cleaned.length > 180 ? `${cleaned.slice(0, 180)}…` : cleaned;
}

async function readGitHubError(resp) {
  try {
    const text = await resp.text();
    if (!text) return "";
    try {
      const parsed = JSON.parse(text);
      const parts = [];
      if (typeof parsed.message === "string" && parsed.message.trim()) {
        parts.push(parsed.message.trim());
      }
      if (Array.isArray(parsed.errors) && parsed.errors.length > 0) {
        const first = parsed.errors[0];
        const msg = typeof first === "string" ? first : first && typeof first.message === "string" ? first.message : "";
        if (msg.trim()) parts.push(msg.trim());
      }
      if (parts.length > 0) return sanitizeErrorDetail(parts.join(" — "));
    } catch {
      // Non-JSON upstream error body; fall back to truncated plain text.
    }
    return sanitizeErrorDetail(text);
  } catch {
    return "";
  }
}

async function upsertRollingContributionPR(repo, token, incomingEntries) {
  const gh = (path, init = {}) => {
    const headers = {
      Accept: "application/vnd.github+json",
      Authorization: `Bearer ${token}`,
      "User-Agent": "Lyris-Contribution-Gateway/1.0",
      "X-GitHub-Api-Version": "2022-11-28",
      ...(init.headers || {}),
    };
    if (init.body !== undefined && !headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/json; charset=utf-8";
    }
    return fetch(`https://api.github.com/repos/${repo}${path}`, {
      ...init,
      headers,
    });
  };

  // 1. Main, read at one commit so the pack and its parent always agree.
  const mainSha = await readRefSha(gh, "main");
  if (!mainSha) throw new Error("GitHub ref main not found");
  const mainPack = await fetchPackAt(gh, mainSha);
  const mainKeys = new Set(
    (mainPack.entries || []).map((e) => `${e.fingerprint}\u001f${e.targetLanguage}`)
  );

  const notInMain = incomingEntries.filter(
    (e) => !mainKeys.has(`${e.fingerprint}\u001f${e.targetLanguage}`)
  );
  if (notInMain.length === 0) {
    return {
      ok: true,
      status: "already_up_to_date",
      addedCount: 0,
      message: "这批译文已在主词库中，无需重复提交。",
    };
  }

  // 2. The rolling branch. While its PR is open, keep adding to it. Once the
  // PR is merged (a squash merge leaves the old commits on the branch) or
  // closed, start the branch again from main, or the next PR conflicts.
  let pr = await findOpenRollingPR(gh, repo);
  let branchSha = await readRefSha(gh, ROLLING_BRANCH);
  if (!pr || !branchSha) {
    const resp = branchSha
      ? await gh(`/git/refs/heads/${ROLLING_BRANCH}`, {
          method: "PATCH",
          body: JSON.stringify({ sha: mainSha, force: true }),
        })
      : await gh("/git/refs", {
          method: "POST",
          body: JSON.stringify({ ref: `refs/heads/${ROLLING_BRANCH}`, sha: mainSha }),
        });
    if (!resp.ok) {
      const detail = await readGitHubError(resp);
      throw new Error(`Reset branch HTTP ${resp.status}${detail ? `: ${detail}` : ""}`);
    }
    branchSha = mainSha;
    pr = null;
  }
  const branchPack = branchSha === mainSha ? mainPack : await fetchPackAt(gh, branchSha);

  const map = new Map();
  for (const e of mainPack.entries || []) {
    map.set(`${e.fingerprint}\u001f${e.targetLanguage}`, e);
  }
  for (const e of branchPack.entries || []) {
    const k = `${e.fingerprint}\u001f${e.targetLanguage}`;
    if (!map.has(k)) map.set(k, e);
  }

  let addedNow = 0;
  const newlyAddedNames = [];
  for (const e of notInMain) {
    const k = `${e.fingerprint}\u001f${e.targetLanguage}`;
    if (!map.has(k)) {
      map.set(k, e);
      addedNow++;
      newlyAddedNames.push(`${e.artist || "Unknown"} — ${e.title || e.lyricsKey}`);
    }
  }

  if (addedNow === 0) {
    return {
      ok: true,
      status: "already_up_to_date",
      addedCount: 0,
      prURL: pr ? pr.html_url : null,
      message: "这批译文已在待审队列中，无需重复提交。",
    };
  }

  // Precompute lowercase sort keys once per entry (avoids O(N log N) allocations).
  const keyed = Array.from(map.values(), (entry) => ({
    entry,
    artist: (entry.artist || "").toLowerCase(),
    title: (entry.title || "").toLowerCase(),
  }));
  keyed.sort((a, b) => {
    if (a.artist !== b.artist) return a.artist < b.artist ? -1 : 1;
    if (a.title !== b.title) return a.title < b.title ? -1 : 1;
    if (a.entry.lyricsKey !== b.entry.lyricsKey) return a.entry.lyricsKey < b.entry.lyricsKey ? -1 : 1;
    if (a.entry.targetLanguage !== b.entry.targetLanguage) {
      return a.entry.targetLanguage < b.entry.targetLanguage ? -1 : 1;
    }
    return a.entry.fingerprint < b.entry.fingerprint ? -1 : 1;
  });
  const mergedEntries = keyed.map((k) => k.entry);

  const generatedOn = formatLosAngelesDate();

  const mergedPack = {
    count: mergedEntries.length,
    entries: mergedEntries,
    formatVersion: 2,
    generatedOn,
  };

  // Compact JSON keeps Worker CPU well under the 10 ms free-tier limit (3-4x faster
  // and ~35% smaller to serialize, hash, upload to GitHub, and download in Lyris).
  const packContentText = `${JSON.stringify(mergedPack)}\n`;
  const jsonBytes = new TextEncoder().encode(packContentText);
  const packSha256 = await sha256Hex(jsonBytes);
  const artistsCount = new Set(
    keyed.map((k) => k.artist.trim()).filter(Boolean)
  ).size;
  const metaJson =
    JSON.stringify(
      {
        formatVersion: 2,
        generatedOn,
        count: mergedEntries.length,
        artistsCount,
        sha256: packSha256,
        bytes: jsonBytes.byteLength,
      },
      null,
      2
    ) + "\n";

  // 3. One commit with both files, on top of the exact commit read above.
  const commitInfoResp = await gh(`/git/commits/${branchSha}`);
  if (!commitInfoResp.ok) {
    const detail = await readGitHubError(commitInfoResp);
    throw new Error(`Read base commit HTTP ${commitInfoResp.status}${detail ? `: ${detail}` : ""}`);
  }
  const baseTreeSha = (await commitInfoResp.json()).tree.sha;

  const treeResp = await gh("/git/trees", {
    method: "POST",
    body: JSON.stringify({
      base_tree: baseTreeSha,
      tree: [
        { path: PACK_PATH, mode: "100644", type: "blob", content: packContentText },
        { path: "translations-meta.json", mode: "100644", type: "blob", content: metaJson },
      ],
    }),
  });
  if (!treeResp.ok) {
    const detail = await readGitHubError(treeResp);
    throw new Error(`Create tree HTTP ${treeResp.status}${detail ? `: ${detail}` : ""}`);
  }
  const newTreeSha = (await treeResp.json()).sha;

  const newCommitResp = await gh("/git/commits", {
    method: "POST",
    body: JSON.stringify({
      message: `chore(pack): add ${addedNow} community sanitized translation(s)`,
      tree: newTreeSha,
      parents: [branchSha],
    }),
  });
  if (!newCommitResp.ok) {
    const detail = await readGitHubError(newCommitResp);
    throw new Error(`Create commit HTTP ${newCommitResp.status}${detail ? `: ${detail}` : ""}`);
  }
  const newCommitSha = (await newCommitResp.json()).sha;

  // Not forced: if another submission moved the branch since it was read,
  // GitHub refuses (422) instead of this commit dropping that one's songs.
  const updateRefResp = await gh(`/git/refs/heads/${ROLLING_BRANCH}`, {
    method: "PATCH",
    body: JSON.stringify({ sha: newCommitSha, force: false }),
  });
  if (updateRefResp.status === 422) {
    throw new Error("另一份投稿刚刚写入，请一分钟后再试");
  }
  if (!updateRefResp.ok) {
    const detail = await readGitHubError(updateRefResp);
    throw new Error(`Update branch ref HTTP ${updateRefResp.status}${detail ? `: ${detail}` : ""}`);
  }

  const pendingTotal = mergedEntries.length - mainKeys.size;
  const title = `共享词包社区投稿汇总（待审新增 ${pendingTotal} 首）`;
  if (!pr) {
    const prResp = await gh("/pulls", {
      method: "POST",
      body: JSON.stringify({
        title,
        head: ROLLING_BRANCH,
        base: "main",
        body: [
          "由 `lyris.duyifo.com` 防刷脱敏网关自动校验并去重汇总：",
          `- 格式校验：\`formatVersion = 2\`，100% \`h1:\` 哈希键，**0 句歌词原文**`,
          `- 当前待审总新增：**${pendingTotal}** 首（主词库 ${mainKeys.size} 首 → 合并后 ${mergedEntries.length} 首）`,
          "- 每次投稿是一个单独的提交，可以逐个提交审阅。",
          "",
          "最近新增曲目：",
          ...newlyAddedNames.slice(0, 20).map((n) => `- ${n}`),
        ].join("\n"),
      }),
    });
    if (prResp.ok) {
      pr = await prResp.json();
    }
  } else {
    await gh(`/pulls/${pr.number}`, { method: "PATCH", body: JSON.stringify({ title }) });
  }

  return {
    ok: true,
    status: "submitted",
    addedCount: addedNow,
    prURL: pr ? pr.html_url : null,
  };
}

async function readRefSha(gh, branch) {
  const resp = await gh(`/git/ref/heads/${branch}`);
  if (resp.status === 404) return null;
  if (!resp.ok) {
    const detail = await readGitHubError(resp);
    throw new Error(`GitHub ref ${branch} HTTP ${resp.status}${detail ? `: ${detail}` : ""}`);
  }
  return (await resp.json()).object.sha;
}

// Through the API at a commit SHA, never raw.githubusercontent.com: raw is
// cached for five minutes, and a stale read would rewrite the pack without
// the songs another submission added in that time.
async function fetchPackAt(gh, commitSha) {
  const resp = await gh(`/contents/${PACK_PATH}?ref=${encodeURIComponent(commitSha)}`, {
    headers: { Accept: "application/vnd.github.raw" },
  });
  if (resp.status === 404) return { entries: [] };
  if (!resp.ok) {
    const detail = await readGitHubError(resp);
    throw new Error(`Read pack at ${commitSha.slice(0, 7)} HTTP ${resp.status}${detail ? `: ${detail}` : ""}`);
  }
  return JSON.parse(await resp.text());
}

async function findOpenRollingPR(gh, repo) {
  const owner = repo.split("/")[0];
  const resp = await gh(`/pulls?state=open&head=${encodeURIComponent(`${owner}:${ROLLING_BRANCH}`)}&base=main`);
  if (!resp.ok) return null;
  const list = await resp.json();
  return Array.isArray(list) && list.length > 0 ? list[0] : null;
}

// Pure-arithmetic America/Los_Angeles YYYY-MM-DD formatter (avoids ~6-15ms
// cold ICU Intl.DateTimeFormat load inside Cloudflare Workers' 10ms CPU limit).
function formatLosAngelesDate(now = new Date()) {
  const year = now.getUTCFullYear();
  const mar1Day = new Date(Date.UTC(year, 2, 1)).getUTCDay();
  const dstStart = Date.UTC(year, 2, 1 + ((7 - mar1Day) % 7) + 7, 10);
  const nov1Day = new Date(Date.UTC(year, 10, 1)).getUTCDay();
  const dstEnd = Date.UTC(year, 10, 1 + ((7 - nov1Day) % 7), 9);
  const ts = now.getTime();
  const offsetHours = ts >= dstStart && ts < dstEnd ? -7 : -8;
  const local = new Date(ts + offsetHours * 3_600_000);
  const y = local.getUTCFullYear();
  const m = String(local.getUTCMonth() + 1).padStart(2, "0");
  const d = String(local.getUTCDate()).padStart(2, "0");
  return `${y}-${m}-${d}`;
}

async function sha256Hex(bytes) {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function jsonResponse(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}
