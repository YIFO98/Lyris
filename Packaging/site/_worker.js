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

    if (request.method === "OPTIONS") {
      return jsonResponse({ ok: true }, 200);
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

  const allowed = await checkRateLimit(clientIP, ctx);
  if (!allowed) {
    return jsonResponse(
      {
        ok: false,
        status: "rate_limited",
        message: "同一网络每小时最多提交 3 次投稿，请稍后再试。",
      },
      429
    );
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

  const repo = env.CONTRIB_REPO || "YIFO98/Lyris-Translations";
  try {
    const result = await upsertRollingContributionPR(repo, env.GITHUB_CONTRIB_TOKEN, validation.entries);
    return jsonResponse(result, 200);
  } catch (err) {
    return jsonResponse(
      {
        ok: false,
        message: `写入待审队列失败：${err instanceof Error ? err.message : String(err)}`,
      },
      502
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

async function checkRateLimit(ip, ctx) {
  if (typeof caches === "undefined" || !caches.default) return true;
  const hourBucket = Math.floor(Date.now() / 3_600_000);
  const keyReq = new Request(`https://rate-limit.lyris.internal/${encodeURIComponent(ip)}/${hourBucket}`);
  const hit = await caches.default.match(keyReq);
  let count = 0;
  if (hit) {
    count = Number(await hit.text()) || 0;
  }
  if (count >= RATE_LIMIT_PER_HOUR) {
    return false;
  }
  const nextResp = new Response(String(count + 1), {
    headers: { "Cache-Control": "public, max-age=3600" },
  });
  if (ctx && typeof ctx.waitUntil === "function") {
    ctx.waitUntil(caches.default.put(keyReq, nextResp));
  } else {
    await caches.default.put(keyReq, nextResp);
  }
  return true;
}

async function upsertRollingContributionPR(repo, token, incomingEntries) {
  const gh = (path, init = {}) =>
    fetch(`https://api.github.com/repos/${repo}${path}`, {
      ...init,
      headers: {
        Accept: "application/vnd.github+json",
        Authorization: `Bearer ${token}`,
        "User-Agent": "Lyris-Contribution-Gateway/1.0",
        "X-GitHub-Api-Version": "2022-11-28",
        ...(init.headers || {}),
      },
    });

  // 1. Read main branch SHA & main pack
  const mainRefResp = await gh("/git/ref/heads/main");
  if (!mainRefResp.ok) throw new Error(`GitHub ref HTTP ${mainRefResp.status}`);
  const mainRef = await mainRefResp.json();
  const mainSha = mainRef.object.sha;

  const mainPack = await fetchBranchPack(gh, "main");
  const mainKeys = new Set(
    (mainPack.entries || []).map((e) => `${e.fingerprint}\u001f${e.targetLanguage}`)
  );

  // Filter strictly against main first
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

  // 2. Check if rolling branch `community-contributions` already exists
  let branchExists = false;
  const branchRefResp = await gh(`/git/ref/heads/${ROLLING_BRANCH}`);
  if (branchRefResp.ok) {
    branchExists = true;
  } else if (branchRefResp.status === 404) {
    const createRef = await gh("/git/refs", {
      method: "POST",
      body: JSON.stringify({
        ref: `refs/heads/${ROLLING_BRANCH}`,
        sha: mainSha,
      }),
    });
    if (!createRef.ok) throw new Error(`Create branch HTTP ${createRef.status}`);
    branchExists = true;
  }

  const baseForMerge = branchExists ? await fetchBranchPack(gh, ROLLING_BRANCH) : mainPack;
  const map = new Map();
  for (const e of mainPack.entries || []) {
    map.set(`${e.fingerprint}\u001f${e.targetLanguage}`, e);
  }
  for (const e of baseForMerge.entries || []) {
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
    const openPR = await findOpenRollingPR(gh, repo);
    return {
      ok: true,
      status: "already_up_to_date",
      addedCount: 0,
      prURL: openPR ? openPR.html_url : null,
      message: "这批译文已在待审队列中，无需重复提交。",
    };
  }

  const mergedEntries = Array.from(map.values()).sort((a, b) => {
    const la = (a.artist || "").toLowerCase();
    const lb = (b.artist || "").toLowerCase();
    if (la !== lb) return la < lb ? -1 : 1;
    const ta = (a.title || "").toLowerCase();
    const tb = (b.title || "").toLowerCase();
    if (ta !== tb) return ta < tb ? -1 : 1;
    if (a.lyricsKey !== b.lyricsKey) return a.lyricsKey < b.lyricsKey ? -1 : 1;
    if (a.targetLanguage !== b.targetLanguage) return a.targetLanguage < b.targetLanguage ? -1 : 1;
    return a.fingerprint < b.fingerprint ? -1 : 1;
  });

  const generatedOn = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Los_Angeles",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());

  const mergedPack = {
    count: mergedEntries.length,
    entries: mergedEntries,
    formatVersion: 2,
    generatedOn,
  };

  const jsonBytes = new TextEncoder().encode(JSON.stringify(mergedPack, null, 2) + "\n");
  const packSha256 = await sha256Hex(jsonBytes);
  const artistsCount = new Set(
    mergedEntries.map((e) => (e.artist || "").trim().toLowerCase()).filter(Boolean)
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

  // Atomic commit updating both translations-pack-v2.json and translations-meta.json
  const branchHeadResp = await gh(`/git/ref/heads/${ROLLING_BRANCH}`);
  if (!branchHeadResp.ok) throw new Error(`Read branch ref HTTP ${branchHeadResp.status}`);
  const branchHeadSha = (await branchHeadResp.json()).object.sha;

  const commitInfoResp = await gh(`/git/commits/${branchHeadSha}`);
  if (!commitInfoResp.ok) throw new Error(`Read base commit HTTP ${commitInfoResp.status}`);
  const baseTreeSha = (await commitInfoResp.json()).tree.sha;

  const packContentText = new TextDecoder("utf-8").decode(jsonBytes);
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
  if (!treeResp.ok) throw new Error(`Create tree HTTP ${treeResp.status}`);
  const newTreeSha = (await treeResp.json()).sha;

  const newCommitResp = await gh("/git/commits", {
    method: "POST",
    body: JSON.stringify({
      message: `chore(pack): add ${addedNow} community sanitized translation(s)`,
      tree: newTreeSha,
      parents: [branchHeadSha],
    }),
  });
  if (!newCommitResp.ok) throw new Error(`Create commit HTTP ${newCommitResp.status}`);
  const newCommitSha = (await newCommitResp.json()).sha;

  const updateRefResp = await gh(`/git/refs/heads/${ROLLING_BRANCH}`, {
    method: "PATCH",
    body: JSON.stringify({ sha: newCommitSha }),
  });
  if (!updateRefResp.ok) throw new Error(`Update branch ref HTTP ${updateRefResp.status}`);

  let pr = await findOpenRollingPR(gh, repo);
  const pendingTotal = mergedEntries.length - mainKeys.size;
  if (!pr) {
    const prResp = await gh("/pulls", {
      method: "POST",
      body: JSON.stringify({
        title: `共享词包社区投稿汇总（待审新增 ${pendingTotal} 首）`,
        head: ROLLING_BRANCH,
        base: "main",
        body: [
          "由 `lyris.duyifo.com` 防刷脱敏网关自动校验并去重汇总：",
          `- 格式校验：\`formatVersion = 2\`，100% \`h1:\` 哈希键，**0 句歌词原文**`,
          `- 当前待审总新增：**${pendingTotal}** 首（主词库 ${mainKeys.size} 首 → 合并后 ${mergedEntries.length} 首）`,
          "",
          "最近新增曲目：",
          ...newlyAddedNames.slice(0, 20).map((n) => `- ${n}`),
        ].join("\n"),
      }),
    });
    if (prResp.ok) {
      pr = await prResp.json();
    }
  }

  return {
    ok: true,
    status: "submitted",
    addedCount: addedNow,
    prURL: pr ? pr.html_url : null,
  };
}

async function fetchBranchPack(gh, branch) {
  const resp = await gh(`/contents/${PACK_PATH}?ref=${encodeURIComponent(branch)}`);
  if (resp.status === 404) {
    return { entries: [], _sha: null };
  }
  if (!resp.ok) throw new Error(`Read ${branch} pack HTTP ${resp.status}`);
  const meta = await resp.json();
  const rawResp = await fetch(meta.download_url);
  if (!rawResp.ok) throw new Error(`Download ${branch} pack HTTP ${rawResp.status}`);
  const pack = await rawResp.json();
  pack._sha = meta.sha;
  return pack;
}

async function findOpenRollingPR(gh, repo) {
  const owner = repo.split("/")[0];
  const resp = await gh(`/pulls?state=open&head=${encodeURIComponent(`${owner}:${ROLLING_BRANCH}`)}&base=main`);
  if (!resp.ok) return null;
  const list = await resp.json();
  return Array.isArray(list) && list.length > 0 ? list[0] : null;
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
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type, X-Turnstile-Token",
    },
  });
}
