importScripts("bridge_config.js");

const CFG = globalThis.SLIMVID_BRIDGE_CONFIG || {
  baseUrl: "http://127.0.0.1:17842",
  token: ""
};

const DEFAULT_SETTINGS = {
  selectedPreset: "balanced",
  autoCompressAfterDownload: false,
  autoCompressUploads: true,
  excludedHosts: []
};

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

// MARK: - Side Panel & Context Menus

async function setupExtension() {
  if (chrome.sidePanel && chrome.sidePanel.setPanelBehavior) {
    try {
      await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
    } catch (err) {
      console.warn("SlimVid: sidePanel behavior error:", err);
    }
  }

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
    });
  }
}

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

// MARK: - Helper: In-Page Toast & OS Notifications

function sendTabToast(tabId, text, kind = "info", durationMs = 3200) {
  if (!tabId) return;
  chrome.tabs.sendMessage(tabId, {
    type: "SLIMVID_TOAST",
    text,
    kind,
    durationMs
  }).catch(() => {});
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

// MARK: - Video Discovery & Web Download (Hotkeys, Context Menu, Side Panel)

async function collectDirectVideoUrlsFromTab(tabId) {
  if (!tabId) return [];
  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      func: () => {
        const urls = [];
        const add = (u) => {
          if (typeof u === "string" && (u.startsWith("http://") || u.startsWith("https://"))) {
            if (!urls.includes(u)) urls.push(u);
          }
        };

        const videos = Array.from(document.querySelectorAll("video"));
        // Prefer currently playing or largest visible videos first.
        videos.sort((a, b) => {
          const aPlaying = !a.paused && !a.ended ? 1 : 0;
          const bPlaying = !b.paused && !b.ended ? 1 : 0;
          if (aPlaying !== bPlaying) return bPlaying - aPlaying;
          const aArea = (a.clientWidth || 0) * (a.clientHeight || 0);
          const bArea = (b.clientWidth || 0) * (b.clientHeight || 0);
          return bArea - aArea;
        });

        for (const v of videos) {
          add(v.currentSrc);
          add(v.src);
          for (const src of v.querySelectorAll("source")) {
            add(src.src);
          }
        }
        return urls;
      }
    });
    const merged = [];
    for (const r of results || []) {
      if (Array.isArray(r.result)) {
        for (const u of r.result) {
          if (!merged.includes(u)) merged.push(u);
        }
      }
    }
    return merged;
  } catch (_err) {
    return [];
  }
}

async function startDownloadFromTab(tab, opts = {}) {
  const settings = await getSettings();
  const targetUrl = opts.explicitUrl || tab?.url || "";

  if (!targetUrl.startsWith("http://") && !targetUrl.startsWith("https://")) {
    const msg = "Откройте вкладку с сайтом (http/https), чтобы скачать видео.";
    if (tab?.id) sendTabToast(tab.id, msg, "warn", 3500);
    return { ok: false, error: msg };
  }

  const autoCompress = opts.forceAutoCompress !== undefined
    ? Boolean(opts.forceAutoCompress)
    : Boolean(settings.autoCompressAfterDownload);

  const preset = opts.preset || settings.selectedPreset || "balanced";
  const directVideoUrls = opts.explicitUrl ? [] : await collectDirectVideoUrlsFromTab(tab?.id);

  if (tab?.id && opts.showToast !== false) {
    sendTabToast(
      tab.id,
      autoCompress ? "Скачиваю и сожму видео с этой страницы…" : "Скачиваю видео с этой страницы…",
      "info",
      3200
    );
  }

  try {
    const resp = await bridgeFetch("/api/download", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        url: targetUrl,
        referer: tab?.url || targetUrl,
        pageTitle: tab?.title || "",
        directVideoUrls,
        autoCompress,
        preset
      })
    });

    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) {
      const errMsg = data.error || `Ошибка запуска скачивания (${resp.status})`;
      if (tab?.id) sendTabToast(tab.id, errMsg, "error", 4500);
      showNotification("SlimVid — ошибка", errMsg);
      return { ok: false, error: errMsg };
    }

    // Watch completion in background so user gets notified even if Side Panel is closed.
    if (opts.watchInBackground) {
      watchBackgroundDownloadJob(data.id, tab?.id);
    }

    return { ok: true, job: data };
  } catch (_err) {
    const msg = "Локальный движок SlimVidBridge не отвечает. Запустите ./scripts/build_app.sh.";
    if (tab?.id) sendTabToast(tab.id, msg, "error", 4500);
    showNotification("SlimVid — мост недоступен", msg);
    return { ok: false, error: msg };
  }
}

async function watchBackgroundDownloadJob(jobId, tabId) {
  const maxPolls = 900; // up to ~18 minutes
  for (let i = 0; i < maxPolls; i += 1) {
    await new Promise((r) => setTimeout(r, 1200));
    try {
      const resp = await bridgeFetch(`/api/jobs/${encodeURIComponent(jobId)}`);
      if (!resp.ok) return;
      const job = await resp.json();

      if (job.status === "downloaded") {
        const size = job.originalSizeText ? ` (${job.originalSizeText})` : "";
        const msg = `Сохранено в Downloads: ${job.outputFileName || job.fileName}${size}`;
        showNotification("Видео скачано", msg);
        if (tabId) sendTabToast(tabId, `✓ ${msg}`, "success", 4200);
        return;
      }

      if (job.status === "completed") {
        const msg = `${job.originalSizeText || ""} → ${job.compressedSizeText || ""} (${job.changeBadge || ""})`;
        showNotification(`Скачано и сжато: ${job.outputFileName || job.fileName}`, msg);
        if (tabId) sendTabToast(tabId, `✓ Скачано и сжато: ${msg}`, "success", 4200);
        return;
      }

      if (job.status === "failed") {
        const err = job.errorMessage || "Не удалось скачать видео.";
        showNotification("SlimVid — ошибка скачивания", err);
        if (tabId) sendTabToast(tabId, err, "error", 5000);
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

// MARK: - Keyboard Commands & Context Menu Listeners

chrome.commands.onCommand.addListener(async (command) => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });

  if (command === "download-current-tab") {
    await startDownloadFromTab(tab, { watchInBackground: true, showToast: true });
  } else if (command === "download-and-compress-tab") {
    await startDownloadFromTab(tab, { forceAutoCompress: true, watchInBackground: true, showToast: true });
  } else if (command === "toggle-auto-compress") {
    const settings = await getSettings();
    const next = !settings.autoCompressUploads;
    await chrome.storage.local.set({ autoCompressUploads: next });
    if (tab?.id) {
      sendTabToast(
        tab.id,
        next
          ? "Автосжатие видео при отправке на сайты: ВКЛ"
          : "Автосжатие видео при отправке на сайты: ВЫКЛ",
        next ? "success" : "info",
        2600
      );
    }
  }
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const explicitUrl = info.srcUrl || info.linkUrl || undefined;
  if (info.menuItemId === "slimvid-download") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      forceAutoCompress: false,
      watchInBackground: true,
      showToast: true
    });
  } else if (info.menuItemId === "slimvid-download-compress") {
    await startDownloadFromTab(tab, {
      explicitUrl,
      forceAutoCompress: true,
      watchInBackground: true,
      showToast: true
    });
  }
});

// MARK: - Runtime Messages from Side Panel / Content Script

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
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

  if (msg.type === "DOWNLOAD_ACTIVE_TAB") {
    (async () => {
      const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
      const result = await startDownloadFromTab(tab, {
        explicitUrl: msg.url || undefined,
        forceAutoCompress: msg.autoCompress,
        preset: msg.preset,
        watchInBackground: false,
        showToast: false
      });
      sendResponse(result);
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
        const preset = msg.preset || settings.selectedPreset || "balanced";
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

    const chunkSize = 1536 * 1024; // 1.5 MB per chunk -> constant ~3 MB RAM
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
