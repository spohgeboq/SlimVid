importScripts("bridge_config.js");

const CFG = globalThis.SLIMVID_BRIDGE_CONFIG || {
  baseUrl: "http://127.0.0.1:17842",
  token: ""
};

const DEFAULT_SETTINGS = {
  activeMode: "video",
  selectedPreset: "balanced",
  selectedImagePreset: "upscale2x",
  selectedImageModel: "photo",
  autoCompressAfterDownload: false,
  autoCompressUploads: true,
  autoCopyToClipboard: true,
  excludedHosts: []
};

// Deduplicate simultaneous triggers from Chrome `commands` + in-page RU/EN keydown fallback.
const recentCommandTimestamps = new Map();
function isDuplicateTrigger(key, windowMs = 1200) {
  const now = Date.now();
  const prev = recentCommandTimestamps.get(key) || 0;
  if (now - prev < windowMs) return true;
  recentCommandTimestamps.set(key, now);
  return false;
}

async function getSettings() {
  return new Promise((resolve) => {
    chrome.storage.local.get(Object.keys(DEFAULT_SETTINGS), (res) => {
      resolve(Object.assign({}, DEFAULT_SETTINGS, res || {}));
    });
  });
}

async function bridgeFetch(path, options = {}) {
  const headers = Object.assign({}, options.headers || {}, {
    "X-SlimVid-Token": CFG.token
  });
  return fetch(`${CFG.baseUrl}${path}`, Object.assign({}, options, { headers }));
}

function base64ToUint8Array(b64) {
  const bin = atob(b64);
  const len = bin.length;
  const bytes = new Uint8Array(len);
  for (let i = 0; i < len; i += 1) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

function uint8ArrayToBase64(bytes) {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

// MARK: - Context Menus & Bridge Settings Sync

async function syncAutoCopySettingToBridge() {
  const settings = await getSettings();
  try {
    await bridgeFetch("/api/settings", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ autoCopyToClipboard: Boolean(settings.autoCopyToClipboard) })
    });
  } catch (_e) {}
}

async function setupExtension() {
  if (chrome.contextMenus) {
    chrome.contextMenus.removeAll(() => {
      chrome.contextMenus.create({
        id: "slimvid-download",
        title: "SlimVid: Скачать видео",
        contexts: ["page", "link", "video"]
      });
      chrome.contextMenus.create({
        id: "slimvid-download-compress",
        title: "SlimVid: Скачать и сразу сжать",
        contexts: ["page", "link", "video"]
      });
      chrome.contextMenus.create({
        id: "slimvid-download-mp3",
        title: "SlimVid: Вытащить звук (MP3)",
        contexts: ["page", "link", "video"]
      });
      chrome.contextMenus.create({
        id: "slimvid-download-m4a",
        title: "SlimVid: Вытащить звук (M4A)",
        contexts: ["page", "link", "video"]
      });
      chrome.contextMenus.create({
        id: "slimvid-img-upscale-2x",
        title: "Улучшить картинку (AI 2×)",
        contexts: ["image"]
      });
      chrome.contextMenus.create({
        id: "slimvid-img-upscale-4x",
        title: "Улучшить картинку (AI 4×)",
        contexts: ["image"]
      });
      chrome.contextMenus.create({
        id: "slimvid-img-remove-bg",
        title: "Вырезать фон (PNG)",
        contexts: ["image"]
      });
      chrome.contextMenus.create({
        id: "slimvid-img-compress",
        title: "Сжать картинку",
        contexts: ["image"]
      });
    });
  }
  syncAutoCopySettingToBridge();
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.autoCopyToClipboard) {
    syncAutoCopySettingToBridge();
  }
});

chrome.runtime.onInstalled.addListener(() => {
  chrome.storage.local.get(Object.keys(DEFAULT_SETTINGS), (existing) => {
    const toSet = {};
    for (const [k, v] of Object.entries(DEFAULT_SETTINGS)) {
      if (existing[k] === undefined) toSet[k] = v;
    }
    if (Object.keys(toSet).length > 0) {
      chrome.storage.local.set(toSet);
    }
  });
  setupExtension();
});

chrome.runtime.onStartup.addListener(setupExtension);
setupExtension();

// MARK: - Reliable Tab Resolution (MV3 Service Worker Safe)

function isHttpUrl(url) {
  return typeof url === "string" && (url.startsWith("http://") || url.startsWith("https://"));
}

async function resolveActiveWebTab(preferredTab = null) {
  if (preferredTab && isHttpUrl(preferredTab.url)) {
    return preferredTab;
  }

  // 1) Active tab in last focused window (works reliably inside MV3 Service Worker & Side Panel).
  const activeLast = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  const firstActive = activeLast.find((t) => isHttpUrl(t.url));
  if (firstActive) return firstActive;

  // 2) If active tab is SlimVid opened in a full tab (chrome-extension://...), find most relevant HTTP tab.
  const allTabs = await chrome.tabs.query({ lastFocusedWindow: true });
  const httpTabs = allTabs.filter((t) => isHttpUrl(t.url));
  if (httpTabs.length > 0) {
    // Prefer audible video tabs first, then most recently accessed.
    httpTabs.sort((a, b) => {
      if (Boolean(a.audible) !== Boolean(b.audible)) return a.audible ? -1 : 1;
      return (b.lastAccessed || 0) - (a.lastAccessed || 0);
    });
    return httpTabs[0];
  }

  // 3) Fallback across all browser windows.
  const anyHttp = (await chrome.tabs.query({})).filter((t) => isHttpUrl(t.url));
  if (anyHttp.length > 0) {
    anyHttp.sort((a, b) => (b.lastAccessed || 0) - (a.lastAccessed || 0));
    return anyHttp[0];
  }

  return preferredTab || activeLast[0] || null;
}

// MARK: - In-Page Toast, Live Job Card & OS Notifications

function sendTabMessageSafe(tabId, payload) {
  if (!tabId) return;
  chrome.tabs.sendMessage(tabId, payload).catch(() => {});
}

function sendTabToast(tabId, text, kind = "info", durationMs = 3200) {
  sendTabMessageSafe(tabId, {
    type: "SLIMVID_TOAST",
    text,
    kind,
    durationMs
  });
}

function showNotification(title, message) {
  chrome.notifications.create({
    type: "basic",
    iconUrl: chrome.runtime.getURL("icons/icon128.png"),
    title: title || "SlimVid",
    message: message || "",
    priority: 1
  });
}

function normalizeVideoIdentity(rawUrl) {
  if (!isHttpUrl(rawUrl)) return "";
  try {
    const u = new URL(rawUrl);
    if (u.hostname.includes("youtube.com") && u.searchParams.get("v")) {
      return `yt:${u.searchParams.get("v")}`;
    }
    if (u.hostname === "youtu.be" && u.pathname.length > 1) {
      return `yt:${u.pathname.slice(1).split("/")[0]}`;
    }
    return `${u.origin}${u.pathname}`;
  } catch (_e) {
    return rawUrl;
  }
}

async function getPendingTimelineForUrl(targetUrl) {
  return new Promise((resolve) => {
    chrome.storage.local.get(["pendingTimeline"], (res) => {
      const tl = res?.pendingTimeline;
      if (!tl || (!tl.start && !tl.end)) {
        resolve(null);
        return;
      }
      // Expire stale timelines after 30 minutes
      if (tl.savedAt && Date.now() - tl.savedAt > 30 * 60 * 1000) {
        chrome.storage.local.remove("pendingTimeline");
        resolve(null);
        return;
      }
      const savedId = normalizeVideoIdentity(tl.tabUrl || "");
      const targetId = normalizeVideoIdentity(targetUrl || "");
      if (savedId && targetId && savedId !== targetId) {
        resolve(null);
        return;
      }
      resolve({
        startTime: (tl.start || "").trim() || null,
        endTime: (tl.end || "").trim() || null
      });
    });
  });
}

async function clearPendingTimeline() {
  return new Promise((resolve) => {
    chrome.storage.local.remove("pendingTimeline", () => resolve());
  });
}

async function getVideoStateFromTab(tabId) {
  if (!tabId) return null;
  try {
    const resp = await chrome.tabs.sendMessage(tabId, { type: "SLIMVID_GET_VIDEO_STATE" });
    if (resp && resp.ok) return resp;
  } catch (_e) {}

  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId },
      func: () => {
        const videos = Array.from(document.querySelectorAll("video")).filter(
          (v) => (isFinite(v.duration) && v.duration > 0) || v.currentTime > 0
        );
        if (videos.length === 0) return null;
        videos.sort((a, b) => {
          const ap = !a.paused && !a.ended ? 1 : 0;
          const bp = !b.paused && !b.ended ? 1 : 0;
          if (ap !== bp) return bp - ap;
          return ((b.clientWidth || 0) * (b.clientHeight || 0)) - ((a.clientWidth || 0) * (a.clientHeight || 0));
        });
        const v = videos[0];
        return {
          ok: true,
          currentTime: isFinite(v.currentTime) ? Math.max(0, v.currentTime) : 0,
          duration: isFinite(v.duration) && v.duration > 0 ? v.duration : null,
          paused: Boolean(v.paused)
        };
      }
    });
    return results?.[0]?.result || null;
  } catch (_e) {
    return null;
  }
}

// MARK: - Video Discovery via Content Script (works on all http/https pages without extra scripting host_permissions)

async function collectDirectVideoUrlsFromTab(tabId) {
  if (!tabId) return [];
  try {
    const resp = await chrome.tabs.sendMessage(tabId, { type: "SLIMVID_SCAN_VIDEOS" });
    if (resp && Array.isArray(resp.urls)) {
      return resp.urls.filter(isHttpUrl);
    }
  } catch (_e) {}

  // Fallback via scripting API if content script hasn't attached to an old tab yet.
  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId },
      func: () => {
        const urls = [];
        const add = (u) => {
          if (typeof u === "string" && (u.startsWith("http://") || u.startsWith("https://")) && !urls.includes(u)) {
            urls.push(u);
          }
        };
        for (const v of document.querySelectorAll("video")) {
          add(v.currentSrc);
          add(v.src);
          for (const s of v.querySelectorAll("source")) add(s.src);
        }
        return urls;
      }
    });
    return results?.[0]?.result || [];
  } catch (_e) {
    return [];
  }
}

// MARK: - Web Video Download Orchestration

async function startDownloadFromTab(providedTab, opts = {}) {
  const settings = await getSettings();
  const explicitUrl = typeof opts.explicitUrl === "string" ? opts.explicitUrl.trim() : "";
  const webTab = explicitUrl ? providedTab : await resolveActiveWebTab(providedTab);
  const targetUrl = explicitUrl || webTab?.url || "";
  const feedbackTabId = opts.feedbackTabId || webTab?.id || providedTab?.id || null;

  if (!isHttpUrl(targetUrl)) {
    const msg = "Откройте вкладку с сайтом (YouTube, TikTok, Vimeo и др.) или вставьте ссылку в SlimVid.";
    if (feedbackTabId && opts.showInPageCard) {
      sendTabToast(feedbackTabId, msg, "warn", 4000);
    }
    return { ok: false, error: msg };
  }

  const autoCompress = opts.forceAutoCompress !== undefined
    ? Boolean(opts.forceAutoCompress)
    : Boolean(settings.autoCompressAfterDownload);

  const preset = opts.preset || settings.selectedPreset || "balanced";
  let startTime = typeof opts.startTime === "string" && opts.startTime.trim() ? opts.startTime.trim() : null;
  let endTime = typeof opts.endTime === "string" && opts.endTime.trim() ? opts.endTime.trim() : null;

  // If triggered by hotkey (⌥⇧S / ⌥⇧C) or context menu, pick up any pending timeline set in the Popup for this video!
  if (!startTime && !endTime && opts.usePendingTimeline !== false) {
    const pending = await getPendingTimelineForUrl(targetUrl);
    if (pending) {
      startTime = pending.startTime;
      endTime = pending.endTime;
    }
  }

  const isAudioMode = preset === "audioMP3" || preset === "audioM4A";
  const hasTimeline = Boolean(startTime || endTime);
  const directVideoUrls = explicitUrl ? [] : await collectDirectVideoUrlsFromTab(webTab?.id);

  // When pasting an explicit URL manually, don't pass the SlimVid tab title as the video title.
  const pageTitle = explicitUrl
    ? ""
    : (webTab?.title || "");

  if (feedbackTabId && opts.showInPageCard) {
    const rangeLabel = hasTimeline ? ` (${startTime || "00:00"}–${endTime || "конец"})` : "";
    sendTabMessageSafe(feedbackTabId, {
      type: "SLIMVID_DOWNLOAD_UPDATE",
      job: {
        id: "pending",
        fileName: pageTitle || new URL(targetUrl).hostname,
        preset,
        status: "downloading",
        fraction: 0,
        statusDetail: isAudioMode
          ? `Извлечение звука (${preset === "audioM4A" ? "M4A" : "MP3"})${rangeLabel}…`
          : (autoCompress ? `Скачивание и сжатие${rangeLabel}…` : (hasTimeline ? `Вырезка отрезка${rangeLabel}…` : "Поиск видео на странице…"))
      }
    });
  }

  try {
    const resp = await bridgeFetch("/api/download", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        url: targetUrl,
        referer: explicitUrl ? targetUrl : (webTab?.url || targetUrl),
        pageTitle,
        directVideoUrls,
        autoCompress,
        preset,
        startTime,
        endTime
      })
    });

    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) {
      const errMsg = data.error || `Ошибка запуска скачивания (${resp.status})`;
      if (feedbackTabId && opts.showInPageCard) {
        sendTabMessageSafe(feedbackTabId, {
          type: "SLIMVID_DOWNLOAD_UPDATE",
          job: { id: "pending", fileName: pageTitle || "Видео", status: "failed", errorMessage: errMsg }
        });
      }
      showNotification("SlimVid — ошибка", errMsg);
      return { ok: false, error: errMsg };
    }

    // One-shot timeline guarantee: always clear saved timeline right after starting a download so it NEVER leaks to the next video.
    await clearPendingTimeline();

    if (opts.watchInBackground) {
      watchJobWithInPageUpdates(data.id, feedbackTabId, Boolean(opts.showInPageCard));
    }

    return { ok: true, job: data };
  } catch (_err) {
    const msg = "Локальный движок SlimVidBridge не отвечает. Запустите ./scripts/build_app.sh.";
    if (feedbackTabId && opts.showInPageCard) {
      sendTabMessageSafe(feedbackTabId, {
        type: "SLIMVID_DOWNLOAD_UPDATE",
        job: { id: "pending", fileName: "SlimVid", status: "failed", errorMessage: msg }
      });
    }
    showNotification("SlimVid — мост недоступен", msg);
    return { ok: false, error: msg };
  }
}

// MARK: - Web Image Upscale / Remove BG / Compress Orchestration

async function grabImageBytesFromTab(tabId, imageUrl) {
  if (!tabId || !imageUrl) return null;
  try {
    const resp = await chrome.tabs.sendMessage(tabId, {
      type: "SLIMVID_GRAB_IMAGE",
      url: imageUrl
    });
    if (resp && resp.ok && resp.base64) return resp;
  } catch (_e) {}
  return null;
}

async function uploadGrabbedImageToBridge(grabbed, preset, model) {
  const bytes = base64ToUint8Array(grabbed.base64);
  const fileName = grabbed.fileName || "image.png";
  const resp = await bridgeFetch("/api/image/process", {
    method: "POST",
    headers: {
      "Content-Type": "application/octet-stream",
      "X-File-Name": encodeURIComponent(fileName),
      "X-Image-Preset": preset,
      "X-Image-Model": model
    },
    body: bytes
  });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok) {
    throw new Error(data.error || `Ошибка обработки фото (${resp.status})`);
  }
  return data;
}

async function startImageFromWeb(opts = {}) {
  const settings = await getSettings();
  const imageUrl = (opts.imageUrl || "").trim();
  const preset = opts.preset || settings.selectedImagePreset || "upscale2x";
  const model = opts.model || settings.selectedImageModel || "photo";
  const tab = opts.tab || null;
  const feedbackTabId = opts.feedbackTabId || tab?.id || null;
  const showInPageCard = Boolean(opts.showInPageCard);

  if (!imageUrl) {
    return { ok: false, error: "Не указана ссылка на изображение." };
  }

  const presetTitle = preset === "upscale4x"
    ? "AI-апскейл 4×"
    : preset === "upscale2x"
      ? "AI-апскейл 2×"
      : preset === "removeBackground"
        ? "Удаление фона"
        : "Сжатие фото";

  if (feedbackTabId && showInPageCard) {
    sendTabMessageSafe(feedbackTabId, {
      type: "SLIMVID_DOWNLOAD_UPDATE",
      job: {
        id: "pending",
        mediaType: "image",
        fileName: presetTitle,
        preset,
        status: "downloading",
        fraction: 0.1,
        statusDetail: "Загрузка изображения…"
      }
    });
  }

  try {
    let job = null;

    // For blob:/data: URLs, grab directly inside the tab and upload bytes to SlimVidBridge.
    if (!isHttpUrl(imageUrl)) {
      const grabbed = await grabImageBytesFromTab(feedbackTabId, imageUrl);
      if (!grabbed) {
        throw new Error("Не удалось прочитать картинку со страницы.");
      }
      job = await uploadGrabbedImageToBridge(grabbed, preset, model);
    } else {
      const resp = await bridgeFetch("/api/image/process-url", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          url: imageUrl,
          referer: tab?.url || imageUrl,
          pageTitle: tab?.title || "",
          preset,
          model
        })
      });
      const data = await resp.json().catch(() => ({}));
      if (!resp.ok) {
        throw new Error(data.error || `Ошибка запуска (${resp.status})`);
      }
      job = data;
    }

    if (opts.watchInBackground && job?.id) {
      watchImageJobWithFallback(job.id, {
        tabId: feedbackTabId,
        showInPageCard,
        imageUrl,
        preset,
        model,
        canFallbackToTabGrab: isHttpUrl(imageUrl) && Boolean(feedbackTabId)
      });
    }

    return { ok: true, job };
  } catch (err) {
    const msg = err?.message || "Локальный движок SlimVidBridge не отвечает.";
    if (feedbackTabId && showInPageCard) {
      sendTabMessageSafe(feedbackTabId, {
        type: "SLIMVID_DOWNLOAD_UPDATE",
        job: { id: "pending", mediaType: "image", fileName: "Фото", status: "failed", errorMessage: msg }
      });
    }
    showNotification("SlimVid — ошибка фото", msg);
    return { ok: false, error: msg };
  }
}

async function watchImageJobWithFallback(jobId, ctx) {
  const maxPolls = 600;
  for (let i = 0; i < maxPolls; i += 1) {
    await new Promise((r) => setTimeout(r, 350));
    try {
      const resp = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}`);
      if (!resp.ok) return;
      const job = await resp.json();

      // If direct URL download failed due to site cookies/hotlink protection, seamlessly grab inside tab & retry!
      if (job.status === "failed" && ctx.canFallbackToTabGrab && job.kind === "image_url") {
        const grabbed = await grabImageBytesFromTab(ctx.tabId, ctx.imageUrl);
        if (grabbed) {
          try {
            const retryJob = await uploadGrabbedImageToBridge(grabbed, ctx.preset, ctx.model);
            if (retryJob?.id) {
              // Remove failed direct-download attempt cleanly and watch the uploaded image job instead.
              bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}`, { method: "DELETE" }).catch(() => {});
              watchImageJobWithFallback(retryJob.id, Object.assign({}, ctx, { canFallbackToTabGrab: false }));
              return;
            }
          } catch (_e) {}
        }
      }

      if (ctx.tabId && ctx.showInPageCard) {
        sendTabMessageSafe(ctx.tabId, { type: "SLIMVID_DOWNLOAD_UPDATE", job });
      }

      if (job.status === "completed" || job.status === "cancelled") {
        return;
      }
      if (job.status === "failed") {
        showNotification("SlimVid — ошибка фото", job.errorMessage || "Не удалось обработать изображение.");
        return;
      }
    } catch (_e) {
      return;
    }
  }
}

async function watchJobWithInPageUpdates(jobId, tabId, showInPageCard) {
  const maxPolls = 1800; // up to ~15 minutes at 500ms interval
  for (let i = 0; i < maxPolls; i += 1) {
    await new Promise((r) => setTimeout(r, 500));
    try {
      const resp = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}`);
      if (!resp.ok) return;
      const job = await resp.json();

      if (tabId && showInPageCard) {
        sendTabMessageSafe(tabId, { type: "SLIMVID_DOWNLOAD_UPDATE", job });
      }

      if (job.status === "downloaded" || job.status === "completed") {
        // Native macOS Floating Pill HUD (SlimVidBridge) + in-page card handle completion cleanly without double notification spam.
        return;
      }

      if (job.status === "failed") {
        showNotification("SlimVid — ошибка скачивания", job.errorMessage || "Не удалось скачать видео.");
        return;
      }

      if (job.status === "cancelled") {
        return;
      }
    } catch (_e) {
      return;
    }
  }
}

async function handleToggleAutoCompress(tabId) {
  const settings = await getSettings();
  const next = !settings.autoCompressUploads;
  await chrome.storage.local.set({ autoCompressUploads: next });
  if (tabId) {
    sendTabToast(
      tabId,
      next
        ? "Автосжатие при отправке видео на сайты: ВКЛ"
        : "Автосжатие при отправке видео на сайты: ВЫКЛ",
      next ? "success" : "info",
      2600
    );
  }
}

// MARK: - Keyboard Commands & Context Menu Listeners

chrome.commands.onCommand.addListener(async (command) => {
  if (isDuplicateTrigger(command)) return;
  const tab = await resolveActiveWebTab();

  if (command === "download-current-tab") {
    await startDownloadFromTab(tab, {
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (command === "download-and-compress-tab") {
    await startDownloadFromTab(tab, {
      forceAutoCompress: true,
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (command === "toggle-auto-compress") {
    await handleToggleAutoCompress(tab?.id);
  }
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const explicitUrl = info.srcUrl || info.linkUrl || undefined;
  if (info.menuItemId === "slimvid-download") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      forceAutoCompress: false,
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (info.menuItemId === "slimvid-download-compress") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      forceAutoCompress: true,
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (info.menuItemId === "slimvid-download-mp3") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      preset: "audioMP3",
      forceAutoCompress: false,
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (info.menuItemId === "slimvid-download-m4a") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      preset: "audioM4A",
      forceAutoCompress: false,
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  } else if (
    info.menuItemId === "slimvid-img-upscale-2x" ||
    info.menuItemId === "slimvid-img-upscale-4x" ||
    info.menuItemId === "slimvid-img-remove-bg" ||
    info.menuItemId === "slimvid-img-compress"
  ) {
    const presetMap = {
      "slimvid-img-upscale-2x": "upscale2x",
      "slimvid-img-upscale-4x": "upscale4x",
      "slimvid-img-remove-bg": "removeBackground",
      "slimvid-img-compress": "compressImage"
    };
    await startImageFromWeb({
      imageUrl: info.srcUrl || info.linkUrl || "",
      tab,
      preset: presetMap[info.menuItemId],
      watchInBackground: true,
      showInPageCard: true,
      feedbackTabId: tab?.id
    });
  }
});

// MARK: - Runtime Messages from Side Panel & Content Script

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || !msg.type) return false;

  if (msg.type === "NOTIFY_BATCH_DONE") {
    showNotification(msg.title || "Сжатие завершено", msg.message || "");
    sendResponse({ ok: true });
    return true;
  }

  if (msg.type === "OPEN_FULL_TAB") {
    chrome.tabs.create({ url: chrome.runtime.getURL("panel.html?mode=tab") });
    sendResponse({ ok: true });
    return true;
  }

  if (msg.type === "GET_TARGET_WEB_TAB") {
    resolveActiveWebTab().then((tab) => {
      sendResponse(tab ? { id: tab.id, url: tab.url, title: tab.title } : null);
    });
    return true;
  }

  if (msg.type === "GET_ACTIVE_VIDEO_STATE") {
    (async () => {
      const tab = await resolveActiveWebTab();
      if (!tab || !isHttpUrl(tab.url)) {
        sendResponse({ ok: false, tabUrl: null });
        return;
      }
      const videoState = await getVideoStateFromTab(tab.id);
      sendResponse(
        videoState && videoState.ok
          ? Object.assign({ tabUrl: tab.url }, videoState)
          : { ok: false, tabUrl: tab.url }
      );
    })();
    return true;
  }

  if (msg.type === "PROCESS_IMAGE_URL") {
    (async () => {
      const result = await startImageFromWeb({
        imageUrl: msg.url || "",
        preset: msg.preset,
        model: msg.model,
        watchInBackground: false,
        showInPageCard: false
      });
      sendResponse(result);
    })();
    return true;
  }

  if (msg.type === "DOWNLOAD_ACTIVE_TAB") {
    (async () => {
      const result = await startDownloadFromTab(null, {
        explicitUrl: msg.url || "",
        forceAutoCompress: msg.autoCompress,
        preset: msg.preset,
        startTime: msg.startTime || null,
        endTime: msg.endTime || null,
        usePendingTimeline: false,
        watchInBackground: false,
        showInPageCard: false
      });
      sendResponse(result);
    })();
    return true;
  }

  // Triggered by physical-key fallback in upload_interceptor.js (works on Russian & English keyboard layouts!).
  if (msg.type === "HOTKEY_COMMAND") {
    const cmd = msg.command;
    if (isDuplicateTrigger(cmd)) {
      sendResponse({ ok: true, deduped: true });
      return true;
    }
    const senderTab = sender?.tab || null;
    (async () => {
      if (cmd === "download-current-tab") {
        await startDownloadFromTab(senderTab, {
          watchInBackground: true,
          showInPageCard: true,
          feedbackTabId: senderTab?.id
        });
      } else if (cmd === "download-and-compress-tab") {
        await startDownloadFromTab(senderTab, {
          forceAutoCompress: true,
          watchInBackground: true,
          showInPageCard: true,
          feedbackTabId: senderTab?.id
        });
      } else if (cmd === "toggle-auto-compress") {
        await handleToggleAutoCompress(senderTab?.id);
      }
      sendResponse({ ok: true });
    })();
    return true;
  }

  // Actions clicked right on the floating in-page download card (Compress / Copy / Finder / Cancel)
  if (msg.type === "INPAGE_JOB_ACTION") {
    const { jobId, action } = msg;
    const senderTabId = sender?.tab?.id;
    (async () => {
      try {
        if (action === "cancel") {
          await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/cancel`, { method: "POST" });
          sendResponse({ ok: true });
        } else if (action === "copy") {
          const r = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/copy`, { method: "POST" });
          sendResponse({ ok: r.ok });
        } else if (action === "reveal") {
          const r = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/reveal`, { method: "POST" });
          sendResponse({ ok: r.ok });
        } else if (action === "compress") {
          const settings = await getSettings();
          const r = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/compress`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ preset: settings.selectedPreset || "balanced" })
          });
          if (r.ok) {
            watchJobWithInPageUpdates(jobId, senderTabId, true);
          }
          sendResponse({ ok: r.ok });
        } else {
          sendResponse({ ok: false });
        }
      } catch (_e) {
        sendResponse({ ok: false });
      }
    })();
    return true;
  }

  return false;
});

// MARK: - Variant A: Chunked Upload Interception Port (100% CSP-proof)

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== "slimvid-intercept") return;

  let uploadId = null;
  let jobId = null;
  let cancelled = false;
  let disconnected = false;
  let polling = false;

  const safePost = (payload) => {
    if (disconnected) return;
    try {
      port.postMessage(payload);
    } catch (_e) {
      disconnected = true;
    }
  };

  port.onDisconnect.addListener(() => {
    disconnected = true;
    if (!cancelled) {
      cancelled = true;
      if (jobId) {
        bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/cancel`, { method: "POST" }).catch(() => {});
      } else if (uploadId) {
        bridgeFetch(`/api/upload/${encodeURIComponent(uploadId)}`, { method: "DELETE" }).catch(() => {});
      }
    }
  });

  port.onMessage.addListener(async (msg) => {
    if (!msg || cancelled) return;

    try {
      if (msg.type === "START") {
        const settings = await getSettings();
        let preset = msg.preset || settings.selectedPreset || "balanced";
        // Never silently turn an uploaded video into audio-only when intercepting a website upload (Telegram/Notion/Gmail).
        if (preset === "audioMP3" || preset === "audioM4A") {
          preset = "balanced";
        }
        const resp = await bridgeFetch("/api/upload/init", {
          method: "POST",
          headers: {
            "X-File-Name": encodeURIComponent(msg.fileName || "video.mov"),
            "X-Preset": preset,
            "X-Job-Kind": "intercept",
            "X-Save-To-Downloads": "false"
          }
        });
        const data = await resp.json().catch(() => ({}));
        if (!resp.ok || !data.uploadId) {
          safePost({ type: "ERROR", error: data.error || "Локальный движок SlimVidBridge недоступен" });
          return;
        }
        uploadId = data.uploadId;
        safePost({ type: "READY", uploadId });
      } else if (msg.type === "CHUNK") {
        if (!uploadId) {
          safePost({ type: "ERROR", error: "Сессия загрузки не инициализирована" });
          return;
        }
        const bytes = base64ToUint8Array(msg.data);
        const resp = await bridgeFetch(`/api/upload/${encodeURIComponent(uploadId)}/chunk`, {
          method: "POST",
          headers: { "Content-Type": "application/octet-stream" },
          body: bytes
        });
        if (!resp.ok) {
          const data = await resp.json().catch(() => ({}));
          safePost({ type: "ERROR", error: data.error || "Ошибка передачи фрагмента" });
          return;
        }
        safePost({ type: "CHUNK_ACK" });
      } else if (msg.type === "FINISH") {
        if (!uploadId) return;
        const resp = await bridgeFetch(`/api/upload/${encodeURIComponent(uploadId)}/finish`, {
          method: "POST"
        });
        const job = await resp.json().catch(() => ({}));
        if (!resp.ok || !job.id) {
          safePost({ type: "ERROR", error: job.error || "Не удалось запустить сжатие" });
          return;
        }
        jobId = job.id;
        uploadId = null;
        safePost({ type: "PROGRESS", job });
        if (!polling) {
          polling = true;
          pollAndStreamResult(jobId);
        }
      } else if (msg.type === "CANCEL") {
        cancelled = true;
        if (jobId) {
          await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}/cancel`, { method: "POST" }).catch(() => {});
        } else if (uploadId) {
          await bridgeFetch(`/api/upload/${encodeURIComponent(uploadId)}`, { method: "DELETE" }).catch(() => {});
        }
        safePost({ type: "CANCELLED" });
      }
    } catch (_err) {
      safePost({ type: "ERROR", error: "Не удалось подключиться к локальному SlimVidBridge" });
    }
  });

  async function pollAndStreamResult(id) {
    while (!cancelled && !disconnected) {
      await new Promise((r) => setTimeout(r, 250));
      if (cancelled || disconnected) return;

      let job;
      try {
        const resp = await bridgeFetch(`/api/jobs/${encodeURIComponent(id)}`);
        if (!resp.ok) {
          safePost({ type: "ERROR", error: "Потеряна связь с задачей сжатия" });
          return;
        }
        job = await resp.json();
      } catch (_e) {
        safePost({ type: "ERROR", error: "Локальный движок не отвечает" });
        return;
      }

      safePost({ type: "PROGRESS", job });

      if (job.status === "failed") {
        safePost({ type: "ERROR", error: job.errorMessage || "Ошибка сжатия" });
        return;
      }
      if (job.status === "cancelled") {
        safePost({ type: "CANCELLED" });
        return;
      }
      if (job.status === "completed") {
        await streamCompressedFileBack(id, job);
        return;
      }
    }
  }

  async function streamCompressedFileBack(id, job) {
    const totalSize = job.compressedSizeBytes || 0;
    const outputFileName = job.outputFileName || "video_compressed.mp4";
    if (totalSize <= 0) {
      safePost({ type: "ERROR", error: "Итоговый файл пустой" });
      return;
    }

    const chunkSize = 1536 * 1024;
    let offset = 0;

    while (offset < totalSize && !cancelled && !disconnected) {
      const end = Math.min(totalSize - 1, offset + chunkSize - 1);
      const resp = await bridgeFetch(`/api/jobs/${encodeURIComponent(id)}/download`, {
        method: "GET",
        headers: { Range: `bytes=${offset}-${end}` }
      });
      if (!resp.ok && resp.status !== 206) {
        safePost({ type: "ERROR", error: "Не удалось получить сжатый файл" });
        return;
      }
      const buf = new Uint8Array(await resp.arrayBuffer());
      safePost({
        type: "RESULT_CHUNK",
        data: uint8ArrayToBase64(buf),
        offset,
        totalSize,
        outputFileName
      });
      offset += buf.length;
      if (buf.length === 0) break;
    }

    if (!cancelled && !disconnected) {
      safePost({ type: "DONE", job, outputFileName });
    }
  }
});
