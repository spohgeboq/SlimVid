(() => {
  "use strict";

  const CFG = globalThis.SLIMVID_BRIDGE_CONFIG || {
    baseUrl: "http://127.0.0.1:17842",
    token: ""
  };

  const SUPPORTED_EXTS = new Set(["mov", "mp4", "m4v", "mkv", "webm"]);

  const PRESETS = {
    balanced: {
      title: "Баланс",
      badge: "Баланс",
      crf: 24,
      isAudio: false,
      ext: "mp4",
      subtitle: "Родное разрешение и FPS · CRF 24 · как оригинал"
    },
    maxQuality: {
      title: "Макс. качество",
      badge: "Макс. качество",
      crf: 20,
      isAudio: false,
      ext: "mp4",
      subtitle: "Родное разрешение и FPS · CRF 20 · максимум деталей"
    },
    webLightweight: {
      title: "Суперлёгкое",
      badge: "Web / TG",
      crf: 25,
      isAudio: false,
      ext: "mp4",
      subtitle: "До 1920px · макс. 30 fps · CRF 25 · Web / Telegram"
    },
    audioMP3: {
      title: "Звук MP3",
      badge: "MP3",
      crf: 0,
      isAudio: true,
      ext: "mp3",
      subtitle: "Только звук · MP3 192 kbps · из видео и ссылок"
    },
    audioM4A: {
      title: "Звук M4A",
      badge: "M4A",
      crf: 0,
      isAudio: true,
      ext: "m4a",
      subtitle: "Только звук · M4A (AAC 192k) · нативный Apple"
    }
  };

  function isAudioPreset(key) {
    return key === "audioMP3" || key === "audioM4A";
  }

  // DOM
  const statusPill = document.getElementById("status-pill");
  const statusText = document.getElementById("status-text");
  const openTabBtn = document.getElementById("open-tab-btn");
  const segBtns = Array.from(document.querySelectorAll(".seg-btn"));
  const presetSubtitle = document.getElementById("preset-subtitle");
  const audioFmtToggle = document.getElementById("audio-fmt-toggle");
  const audioFmtBtns = Array.from(document.querySelectorAll(".audio-fmt-btn"));
  const downloadTabBtn = document.getElementById("download-tab-btn");
  const downloadTabLabel = document.getElementById("download-tab-label");
  const urlForm = document.getElementById("url-form");
  const urlInput = document.getElementById("url-input");
  const urlSubmitBtn = document.getElementById("url-submit-btn");
  const timeStartInput = document.getElementById("time-start");
  const timeEndInput = document.getElementById("time-end");
  const timeClearBtn = document.getElementById("time-clear-btn");
  const timeHint = document.getElementById("time-hint");
  const autoCompressDlRow = document.getElementById("auto-compress-dl-row");
  const autoCompressDlCheck = document.getElementById("auto-compress-dl");
  const autoCompressDlLabel = document.getElementById("auto-compress-dl-label");
  const autoCopyToggle = document.getElementById("auto-copy-toggle");
  const autoInterceptToggle = document.getElementById("auto-intercept-toggle");
  const siteExcludeBtn = document.getElementById("site-exclude-btn");
  const bannerEl = document.getElementById("banner");
  const bannerText = document.getElementById("banner-text");
  const bannerClose = document.getElementById("banner-close");
  const offlineBanner = document.getElementById("offline-banner");
  const retryConnectBtn = document.getElementById("retry-connect-btn");
  const emptyState = document.getElementById("empty-state");
  const emptyTitle = document.getElementById("empty-title");
  const queueState = document.getElementById("queue-state");
  const pickFilesBtn = document.getElementById("pick-files-btn");
  const addMoreBtn = document.getElementById("add-more-btn");
  const queueCounter = document.getElementById("queue-counter");
  const jobListEl = document.getElementById("job-list");
  const outputDirLabel = document.getElementById("output-dir-label");
  const savedTotalEl = document.getElementById("saved-total");
  const clearBtn = document.getElementById("clear-btn");
  const dropOverlay = document.getElementById("drop-overlay");
  const dropOverlayTitle = document.getElementById("drop-overlay-title");
  const dropOverlayPreset = document.getElementById("drop-overlay-preset");
  const fileInput = document.getElementById("file-input");

  // State
  let selectedPreset = "balanced";
  let lastAudioPreset = "audioMP3";
  let autoCompressAfterDownload = false;
  let autoCopyToClipboard = true;
  let autoCompressUploads = true;
  let excludedHosts = [];
  let activeTabHost = null;
  const isTabMode = new URLSearchParams(window.location.search).get("mode") === "tab";

  let bridgeConnected = false;
  let bridgeReady = false;
  let eventSource = null;
  let reconnectTimer = null;
  let bannerTimer = null;
  let dragDepth = 0;

  const serverJobs = new Map();
  const uploadingJobs = new Map();
  const thumbnails = new Map();
  const copiedTimers = new Map();
  const copiedJobIds = new Set();

  let prevActiveCount = 0;
  let batchCompleted = [];

  // Mode: Popup vs Full Tab
  if (isTabMode) {
    document.body.classList.add("mode-tab");
    openTabBtn.classList.add("hidden");
  }

  // Restore saved settings
  if (chrome.storage && chrome.storage.local) {
    chrome.storage.local.get(
      ["selectedPreset", "autoCompressAfterDownload", "autoCopyToClipboard", "autoCompressUploads", "excludedHosts"],
      (res) => {
        if (!res) return;
        if (res.selectedPreset && PRESETS[res.selectedPreset]) {
          setPreset(res.selectedPreset, false);
        }
        if (typeof res.autoCompressAfterDownload === "boolean") {
          autoCompressAfterDownload = res.autoCompressAfterDownload;
          autoCompressDlCheck.checked = autoCompressAfterDownload;
        }
        if (typeof res.autoCopyToClipboard === "boolean") {
          autoCopyToClipboard = res.autoCopyToClipboard;
          autoCopyToggle.checked = autoCopyToClipboard;
        }
        if (typeof res.autoCompressUploads === "boolean") {
          autoCompressUploads = res.autoCompressUploads;
          autoInterceptToggle.checked = autoCompressUploads;
        }
        if (Array.isArray(res.excludedHosts)) {
          excludedHosts = res.excludedHosts;
        }
        refreshActiveTabHost();
      }
    );

    chrome.storage.onChanged.addListener((changes, area) => {
      if (area !== "local") return;
      if (changes.autoCompressUploads) {
        autoCompressUploads = Boolean(changes.autoCompressUploads.newValue);
        autoInterceptToggle.checked = autoCompressUploads;
      }
      if (changes.excludedHosts) {
        excludedHosts = Array.isArray(changes.excludedHosts.newValue)
          ? changes.excludedHosts.newValue
          : [];
        updateSiteExcludePill();
      }
    });
  }

  function refreshActiveTabHost() {
    if (!chrome.runtime || !chrome.runtime.sendMessage) return;
    chrome.runtime.sendMessage({ type: "GET_TARGET_WEB_TAB" }, (tab) => {
      const urlStr = tab?.url || "";
      if (urlStr.startsWith("http://") || urlStr.startsWith("https://")) {
        try {
          activeTabHost = new URL(urlStr).hostname;
          downloadTabBtn.title = `Скачать видео с ${activeTabHost} (${tab.title || ""}) · ⌥⇧S`;
        } catch (_e) {
          activeTabHost = null;
        }
      } else {
        activeTabHost = null;
        downloadTabBtn.title = "Скачать видео с текущей вкладки (⌥⇧S)";
      }
      updateSiteExcludePill();
    });
  }

  if (chrome.tabs && chrome.tabs.onActivated) {
    chrome.tabs.onActivated.addListener(() => refreshActiveTabHost());
    chrome.tabs.onUpdated.addListener((_id, info) => {
      if (info.url) refreshActiveTabHost();
    });
  }

  function updateSiteExcludePill() {
    if (!activeTabHost) {
      siteExcludeBtn.classList.add("hidden");
      return;
    }
    const excluded = excludedHosts.includes(activeTabHost);
    siteExcludeBtn.classList.remove("hidden");
    siteExcludeBtn.classList.toggle("excluded", excluded);
    siteExcludeBtn.textContent = excluded ? `Выкл: ${activeTabHost}` : activeTabHost;
    siteExcludeBtn.title = excluded
      ? `Включить автосжатие обратно на ${activeTabHost}`
      : `Исключить ${activeTabHost} из автосжатия при отправке`;
  }

  function setPreset(key, persist = true) {
    if (!PRESETS[key]) return;
    selectedPreset = key;
    const audioMode = isAudioPreset(key);
    if (audioMode) lastAudioPreset = key;

    const activeTabKey = audioMode ? "audio" : key;
    segBtns.forEach((btn) => {
      const active = btn.dataset.preset === activeTabKey;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-selected", active ? "true" : "false");
    });

    audioFmtToggle.classList.toggle("hidden", !audioMode);
    audioFmtBtns.forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.audioPreset === key);
    });

    const info = PRESETS[key];
    presetSubtitle.textContent = info.subtitle;
    if (audioMode) {
      downloadTabLabel.textContent = `Звук ${info.badge}`;
      autoCompressDlCheck.disabled = true;
      autoCompressDlRow.classList.add("is-disabled");
      autoCompressDlLabel.textContent = `Скачает сразу аудио (${info.badge})`;
      emptyTitle.textContent = `Вытащить звук (${info.badge})`;
      dropOverlayTitle.textContent = `Отпустите, чтобы извлечь ${info.badge}`;
      dropOverlayPreset.textContent = `Только звук · ${info.badge} 192 kbps`;
    } else {
      downloadTabLabel.textContent = "С вкладки";
      autoCompressDlCheck.disabled = false;
      autoCompressDlRow.classList.remove("is-disabled");
      autoCompressDlLabel.textContent = "Сжимать сразу после скачивания";
      emptyTitle.textContent = "Перетащите видео сюда";
      dropOverlayTitle.textContent = "Отпустите, чтобы сжать";
      dropOverlayPreset.textContent = `Пресет: ${info.title} · CRF ${info.crf}`;
    }

    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ selectedPreset: key });
    }
    render();
  }

  function updateTimecodeControls() {
    const hasValues = Boolean(timeStartInput.value.trim() || timeEndInput.value.trim());
    timeClearBtn.classList.toggle("hidden", !hasValues);
    timeHint.classList.toggle("hidden", hasValues);
  }

  function isValidTimecodeFormat(raw) {
    const trimmed = raw.trim();
    if (!trimmed) return true;
    return /^(\d+(?:[.,]\d+)?|\d+:[0-5]?\d(?:[.,]\d+)?|\d+:[0-5]?\d:[0-5]?\d(?:[.,]\d+)?)$/.test(trimmed);
  }

  function showBanner(text, kind = "info") {
    clearTimeout(bannerTimer);
    bannerText.textContent = text;
    bannerEl.className = "banner" + (kind === "warn" ? " warn" : kind === "err" ? " err" : "");
    bannerEl.classList.remove("hidden");
    if (kind !== "err") {
      bannerTimer = setTimeout(() => bannerEl.classList.add("hidden"), 4500);
    }
  }

  function formatBytes(bytes) {
    if (bytes == null || !isFinite(bytes) || bytes < 0) return "0 Б";
    if (bytes < 1000) return `${bytes} Б`;
    const units = ["КБ", "МБ", "ГБ", "ТБ"];
    let val = bytes / 1000;
    let idx = 0;
    while (val >= 1000 && idx < units.length - 1) {
      val /= 1000;
      idx += 1;
    }
    const formatted = val >= 100 ? Math.round(val).toString() : val.toFixed(1).replace(".", ",");
    return `${formatted} ${units[idx]}`;
  }

  function isActiveStatus(status) {
    return (
      status === "uploading" ||
      status === "queued" ||
      status === "downloading" ||
      status === "probing" ||
      status === "compressing"
    );
  }

  // MARK: - Bridge Connection & SSE

  async function apiFetch(path, options = {}) {
    const headers = Object.assign({}, options.headers || {}, {
      "X-SlimVid-Token": CFG.token
    });
    return fetch(`${CFG.baseUrl}${path}`, Object.assign({}, options, { headers }));
  }

  async function checkHealthAndConnect() {
    setStatus("connecting", "Подключение…");
    try {
      const resp = await apiFetch("/api/health");
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const health = await resp.json();
      bridgeConnected = true;
      bridgeReady = Boolean(health.ffmpegReady);

      if (health.outputDirectory) {
        const shortDir = health.outputDirectory.replace(/^\/Users\/[^/]+/, "~");
        outputDirLabel.textContent = shortDir;
        outputDirLabel.title = `Папка сохранения: ${health.outputDirectory}`;
      }

      if (health.ffmpegReady) {
        const tipParts = [health.ffmpegPath || ""];
        if (health.ytDlpVersion) tipParts.push(health.ytDlpVersion);
        else tipParts.push("yt-dlp не установлен (brew install yt-dlp)");
        setStatus("ready", health.ffmpegVersion || "FFmpeg готов", tipParts.filter(Boolean).join(" · "));
        offlineBanner.classList.add("hidden");
      } else {
        setStatus("error", "Нет FFmpeg", health.error || "");
        showBanner(health.error || "FFmpeg не найден на этом Mac.", "err");
        offlineBanner.classList.add("hidden");
      }

      setControlsEnabled(bridgeReady);
      connectSSE();
    } catch (_err) {
      bridgeConnected = false;
      bridgeReady = false;
      setStatus("error", "Мост не запущен");
      offlineBanner.classList.remove("hidden");
      setControlsEnabled(false);
      scheduleReconnect();
    }
  }

  function setControlsEnabled(enabled) {
    pickFilesBtn.disabled = !enabled;
    addMoreBtn.disabled = !enabled;
    downloadTabBtn.disabled = !enabled;
    urlSubmitBtn.disabled = !enabled;
  }

  function setStatus(state, label, tooltip = "") {
    statusPill.className = `status-pill status-${state}`;
    statusText.textContent = label;
    if (tooltip) statusPill.title = tooltip;
  }

  function connectSSE() {
    if (eventSource) {
      eventSource.close();
      eventSource = null;
    }
    const url = `${CFG.baseUrl}/api/events?token=${encodeURIComponent(CFG.token)}`;
    const es = new EventSource(url);
    eventSource = es;

    es.addEventListener("snapshot", (ev) => {
      try {
        const list = JSON.parse(ev.data);
        serverJobs.clear();
        for (const job of list) {
          serverJobs.set(job.id, job);
        }
        prevActiveCount = countActiveJobs();
        render();
      } catch (e) {
        console.warn("SlimVid snapshot parse error:", e);
      }
    });

    es.addEventListener("job", (ev) => {
      try {
        const job = JSON.parse(ev.data);
        serverJobs.set(job.id, job);
        prevActiveCount = countActiveJobs();
        render();
      } catch (e) {
        console.warn("SlimVid job parse error:", e);
      }
    });

    es.addEventListener("job_removed", (ev) => {
      try {
        const { id } = JSON.parse(ev.data);
        serverJobs.delete(id);
        thumbnails.delete(id);
        render();
      } catch (_e) {}
    });

    es.onerror = () => {
      es.close();
      if (eventSource === es) eventSource = null;
      bridgeConnected = false;
      setStatus("connecting", "Переподключение…");
      scheduleReconnect();
    };
  }

  function scheduleReconnect() {
    clearTimeout(reconnectTimer);
    reconnectTimer = setTimeout(() => {
      checkHealthAndConnect();
    }, 2500);
  }

  function countActiveJobs() {
    let count = uploadingJobs.size;
    for (const job of serverJobs.values()) {
      if (isActiveStatus(job.status)) count += 1;
    }
    return count;
  }

  function checkBatchNotification() {
    const activeNow = countActiveJobs();
    if (prevActiveCount > 0 && activeNow === 0 && batchCompleted.length > 0) {
      const done = batchCompleted.filter((j) => j.kind !== "intercept");
      batchCompleted = [];
      if (done.length === 0) {
        prevActiveCount = activeNow;
        return;
      }

      let origSum = 0;
      let compSum = 0;
      for (const j of done) {
        origSum += j.originalSizeBytes || 0;
        compSum += j.compressedSizeBytes || 0;
      }
      const pct = origSum > 0 ? Math.round(((origSum - compSum) / origSum) * 100) : 0;
      const changeStr = pct > 0 ? `−${pct}%` : pct < 0 ? `+${Math.abs(pct)}%` : "0%";

      let title;
      let message;
      if (done.length === 1) {
        title = `Готово: ${done[0].outputFileName || done[0].fileName}`;
        message = `${formatBytes(origSum)} → ${formatBytes(compSum)} (${changeStr})`;
      } else {
        const saved = Math.max(0, origSum - compSum);
        title = `Сжато видео: ${done.length}`;
        message = `${formatBytes(origSum)} → ${formatBytes(compSum)} (${changeStr}), сэкономлено ${formatBytes(saved)}`;
      }

      if (chrome.runtime && chrome.runtime.sendMessage) {
        chrome.runtime.sendMessage({ type: "NOTIFY_BATCH_DONE", title, message }).catch(() => {});
      }
    }
    prevActiveCount = activeNow;
  }

  // MARK: - Web Download Trigger

  async function triggerWebDownload(explicitUrl = "") {
    if (!bridgeConnected || !bridgeReady) {
      showBanner("Сначала убедитесь, что локальный SlimVidBridge запущен.", "err");
      checkHealthAndConnect();
      return;
    }

    if (explicitUrl) {
      const trimmed = explicitUrl.trim();
      if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
        showBanner("Введите корректную ссылку http:// или https://", "warn");
        return;
      }
    }

    const startTime = timeStartInput.value.trim();
    const endTime = timeEndInput.value.trim();
    if (!isValidTimecodeFormat(startTime) || !isValidTimecodeFormat(endTime)) {
      showBanner("Неверный таймкод. Используйте ММ:СС или ЧЧ:ММ:СС (например, 01:15).", "warn");
      return;
    }

    downloadTabBtn.disabled = true;
    urlSubmitBtn.disabled = true;

    chrome.runtime.sendMessage(
      {
        type: "DOWNLOAD_ACTIVE_TAB",
        url: explicitUrl ? explicitUrl.trim() : "",
        autoCompress: autoCompressAfterDownload,
        preset: selectedPreset,
        startTime: startTime || null,
        endTime: endTime || null
      },
      (res) => {
        downloadTabBtn.disabled = !bridgeReady;
        urlSubmitBtn.disabled = !bridgeReady;
        if (!res || !res.ok) {
          showBanner(res?.error || "Не удалось начать скачивание с вкладки.", "err");
        } else if (explicitUrl) {
          urlInput.value = "";
        }
      }
    );
  }

  async function compressDownloadedJob(id) {
    try {
      const resp = await apiFetch(`/api/jobs/${encodeURIComponent(id)}/compress`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ preset: selectedPreset })
      });
      if (!resp.ok) {
        const err = await resp.json().catch(() => ({}));
        showBanner(err.error || "Не удалось запустить сжатие.", "err");
      }
    } catch (_e) {
      showBanner("Не удалось связаться с SlimVidBridge.", "err");
    }
  }

  // MARK: - Local Video Thumbnail Extraction

  function extractThumbnail(file) {
    return new Promise((resolve) => {
      const ext = (file.name.split(".").pop() || "").toLowerCase();
      if (ext === "mkv") {
        resolve(null);
        return;
      }
      const objectUrl = URL.createObjectURL(file);
      const video = document.createElement("video");
      video.muted = true;
      video.playsInline = true;
      video.preload = "metadata";

      let settled = false;
      const done = (val) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        URL.revokeObjectURL(objectUrl);
        resolve(val);
      };

      const timer = setTimeout(() => done(null), 2500);

      video.onloadeddata = () => {
        try {
          const targetTime = isFinite(video.duration) && video.duration > 0.6 ? 0.4 : 0;
          if (targetTime > 0) video.currentTime = targetTime;
          else captureFrame();
        } catch (_e) {
          captureFrame();
        }
      };

      video.onseeked = captureFrame;
      video.onerror = () => done(null);

      function captureFrame() {
        try {
          if (!video.videoWidth || !video.videoHeight) {
            done(null);
            return;
          }
          const canvas = document.createElement("canvas");
          const w = 112;
          const h = 78;
          canvas.width = w;
          canvas.height = h;
          const ctx = canvas.getContext("2d");
          const scale = Math.max(w / video.videoWidth, h / video.videoHeight);
          const sw = video.videoWidth * scale;
          const sh = video.videoHeight * scale;
          ctx.drawImage(video, (w - sw) / 2, (h - sh) / 2, sw, sh);
          done(canvas.toDataURL("image/jpeg", 0.72));
        } catch (_e) {
          done(null);
        }
      }

      video.src = objectUrl;
    });
  }

  // MARK: - Enqueue Local Files (Drag & Drop / Picker)

  function enqueueFiles(fileList) {
    if (!bridgeConnected || !bridgeReady) {
      showBanner("Сначала убедитесь, что локальный движок SlimVidBridge запущен.", "err");
      checkHealthAndConnect();
      return;
    }

    const files = Array.from(fileList || []);
    const valid = [];
    let skipped = 0;

    for (const file of files) {
      const ext = (file.name.split(".").pop() || "").toLowerCase();
      if (SUPPORTED_EXTS.has(ext)) valid.push(file);
      else skipped += 1;
    }

    if (valid.length === 0) {
      if (skipped > 0) {
        showBanner("Поддерживаются только видео: .mov, .mp4, .m4v, .mkv, .webm", "warn");
      }
      return;
    }

    if (skipped > 0) {
      showBanner(`Добавлено видео: ${valid.length}. Пропущено неподдерживаемых: ${skipped}.`, "info");
    }

    if (countActiveJobs() === 0) batchCompleted = [];

    const preset = selectedPreset;
    for (const file of valid) {
      uploadAndCompressFile(file, preset);
    }
  }

  function uploadAndCompressFile(file, preset) {
    const tempId = `upload-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
    const placeholder = {
      id: tempId,
      kind: "compress",
      fileName: file.name,
      preset,
      presetBadge: PRESETS[preset].badge,
      status: "uploading",
      uploadFraction: 0,
      originalSizeBytes: file.size,
      createdAt: Date.now() / 1000,
      xhr: null
    };

    uploadingJobs.set(tempId, placeholder);
    prevActiveCount = countActiveJobs();
    render();

    extractThumbnail(file).then((dataUrl) => {
      if (!dataUrl) return;
      thumbnails.set(tempId, dataUrl);
      if (placeholder.serverId) thumbnails.set(placeholder.serverId, dataUrl);
      render();
    });

    const xhr = new XMLHttpRequest();
    placeholder.xhr = xhr;

    xhr.open("POST", `${CFG.baseUrl}/api/compress`, true);
    xhr.setRequestHeader("X-SlimVid-Token", CFG.token);
    xhr.setRequestHeader("X-File-Name", encodeURIComponent(file.name));
    xhr.setRequestHeader("X-Preset", preset);
    xhr.setRequestHeader("Content-Type", "application/octet-stream");

    xhr.upload.onprogress = (ev) => {
      if (ev.lengthComputable && ev.total > 0) {
        placeholder.uploadFraction = Math.min(0.99, ev.loaded / ev.total);
        render();
      }
    };

    xhr.onload = () => {
      uploadingJobs.delete(tempId);
      if (xhr.status >= 200 && xhr.status < 300) {
        try {
          const job = JSON.parse(xhr.responseText);
          placeholder.serverId = job.id;
          if (thumbnails.has(tempId)) {
            thumbnails.set(job.id, thumbnails.get(tempId));
            thumbnails.delete(tempId);
          }
          if (!serverJobs.has(job.id)) serverJobs.set(job.id, job);
        } catch (_e) {}
      } else {
        let msg = `Ошибка передачи (${xhr.status})`;
        try {
          const errObj = JSON.parse(xhr.responseText);
          if (errObj.error) msg = errObj.error;
        } catch (_e) {}
        showBanner(`${file.name}: ${msg}`, "err");
      }
      prevActiveCount = countActiveJobs();
      render();
    };

    xhr.onerror = () => {
      uploadingJobs.delete(tempId);
      showBanner(`Не удалось передать «${file.name}» локальному движку.`, "err");
      prevActiveCount = countActiveJobs();
      render();
    };

    xhr.onabort = () => {
      uploadingJobs.delete(tempId);
      thumbnails.delete(tempId);
      prevActiveCount = countActiveJobs();
      render();
    };

    xhr.send(file);
  }

  // MARK: - Job Actions

  async function cancelJob(id) {
    if (uploadingJobs.has(id)) {
      const up = uploadingJobs.get(id);
      if (up.xhr) up.xhr.abort();
      uploadingJobs.delete(id);
      render();
      return;
    }
    try {
      await apiFetch(`/api/jobs/${encodeURIComponent(id)}/cancel`, { method: "POST" });
    } catch (_e) {
      showBanner("Не удалось отменить задачу.", "err");
    }
  }

  async function removeJob(id) {
    if (uploadingJobs.has(id)) {
      cancelJob(id);
      return;
    }
    try {
      await apiFetch(`/api/jobs/${encodeURIComponent(id)}`, { method: "DELETE" });
      serverJobs.delete(id);
      thumbnails.delete(id);
      render();
    } catch (_e) {}
  }

  async function clearFinished() {
    try {
      await apiFetch("/api/jobs/clear", { method: "POST" });
      for (const [id, job] of Array.from(serverJobs.entries())) {
        if (!isActiveStatus(job.status)) {
          serverJobs.delete(id);
          thumbnails.delete(id);
        }
      }
      render();
    } catch (_e) {}
  }

  async function copyJobFile(id) {
    try {
      const resp = await apiFetch(`/api/jobs/${encodeURIComponent(id)}/copy`, { method: "POST" });
      if (!resp.ok) {
        const err = await resp.json().catch(() => ({}));
        showBanner(err.error || "Не удалось скопировать файл в буфер обмена.", "err");
        return;
      }
      copiedJobIds.add(id);
      clearTimeout(copiedTimers.get(id));
      copiedTimers.set(
        id,
        setTimeout(() => {
          copiedJobIds.delete(id);
          render();
        }, 2000)
      );
      render();
    } catch (_e) {
      showBanner("Не удалось связаться с SlimVidBridge.", "err");
    }
  }

  async function revealJobFile(id) {
    try {
      const resp = await apiFetch(`/api/jobs/${encodeURIComponent(id)}/reveal`, { method: "POST" });
      if (!resp.ok) {
        const err = await resp.json().catch(() => ({}));
        showBanner(err.error || "Готовый файл не найден на диске.", "err");
      }
    } catch (_e) {
      showBanner("Не удалось открыть Finder.", "err");
    }
  }

  // MARK: - Render

  function getOrderedJobs() {
    const all = [
      ...Array.from(serverJobs.values()),
      ...Array.from(uploadingJobs.values())
    ];
    all.sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0)); // newest on top
    return all;
  }

  function render() {
    const jobs = getOrderedJobs();

    if (jobs.length === 0) {
      emptyState.classList.remove("hidden");
      queueState.classList.add("hidden");
      clearBtn.classList.add("hidden");
      savedTotalEl.classList.add("hidden");
      return;
    }

    emptyState.classList.add("hidden");
    queueState.classList.remove("hidden");

    const activeCount = jobs.filter((j) => isActiveStatus(j.status)).length;
    const completedCount = jobs.filter((j) => j.status === "completed" || j.status === "downloaded").length;
    const finishedCount = jobs.filter((j) => !isActiveStatus(j.status)).length;

    if (activeCount > 0) {
      queueCounter.textContent = `В работе: ${activeCount} из ${jobs.length}`;
      queueCounter.className = "queue-counter";
    } else if (completedCount > 0) {
      queueCounter.textContent = `Готово: ${completedCount}`;
      queueCounter.className = "queue-counter done";
    } else {
      queueCounter.textContent = `Файлов: ${jobs.length}`;
      queueCounter.className = "queue-counter";
    }

    clearBtn.classList.toggle("hidden", finishedCount === 0);

    let savedBytes = 0;
    for (const j of jobs) {
      if (j.status === "completed" && j.originalSizeBytes && j.compressedSizeBytes) {
        savedBytes += Math.max(0, j.originalSizeBytes - j.compressedSizeBytes);
      }
    }
    if (savedBytes > 0) {
      savedTotalEl.textContent = `−${formatBytes(savedBytes)}`;
      savedTotalEl.title = `Всего сэкономлено ${formatBytes(savedBytes)}`;
      savedTotalEl.classList.remove("hidden");
    } else {
      savedTotalEl.classList.add("hidden");
    }

    const fragment = document.createDocumentFragment();
    for (const job of jobs) {
      fragment.appendChild(buildJobCard(job));
    }
    jobListEl.replaceChildren(fragment);
  }

  function buildJobCard(job) {
    const card = document.createElement("article");
    card.className = "job-card" + (job.status === "failed" ? " failed" : "");

    const top = document.createElement("div");
    top.className = "job-top";

    const thumb = document.createElement("div");
    thumb.className = "thumb";
    const thumbData = thumbnails.get(job.id);
    const jobIsAudio = isAudioPreset(job.preset);
    if (thumbData && !jobIsAudio) {
      const img = document.createElement("img");
      img.src = thumbData;
      img.alt = "";
      thumb.appendChild(img);
    } else if (jobIsAudio) {
      thumb.innerHTML = `<svg width="18" height="18" viewBox="0 0 24 24" fill="none"><path d="M9 18V6L20 4V16" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/><circle cx="6.5" cy="18" r="2.5" stroke="currentColor" stroke-width="1.8"/><circle cx="17.5" cy="16" r="2.5" stroke="currentColor" stroke-width="1.8"/></svg>`;
    } else if (job.kind === "download") {
      thumb.innerHTML = `<svg width="18" height="18" viewBox="0 0 24 24" fill="none"><circle cx="12" cy="12" r="9" stroke="currentColor" stroke-width="1.8"/><path d="M12 7.5V15M12 15L8.8 11.8M12 15L15.2 11.8" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    } else {
      thumb.innerHTML = `<svg width="18" height="18" viewBox="0 0 24 24" fill="none"><rect x="3" y="5" width="18" height="14" rx="2.5" stroke="currentColor" stroke-width="1.8"/><path d="M10 9.5L15 12L10 14.5V9.5Z" fill="currentColor"/></svg>`;
    }
    if (job.status === "completed") {
      const check = document.createElement("span");
      check.className = "thumb-check";
      check.textContent = "✓";
      thumb.appendChild(check);
    } else if (job.status === "downloaded") {
      const check = document.createElement("span");
      check.className = "thumb-check dl";
      check.textContent = "↓";
      thumb.appendChild(check);
    }
    top.appendChild(thumb);

    const info = document.createElement("div");
    info.className = "job-info";

    const nameRow = document.createElement("div");
    nameRow.className = "job-name-row";

    const nameEl = document.createElement("span");
    nameEl.className = "job-name";
    nameEl.textContent = job.fileName;
    nameEl.title = job.outputPath || job.sourceURL || job.fileName;
    nameRow.appendChild(nameEl);

    const badge = document.createElement("span");
    if (job.kind === "intercept") {
      badge.className = "preset-badge web-tag";
      badge.textContent = "На сайт";
    } else if (jobIsAudio) {
      badge.className = "preset-badge web-tag";
      badge.textContent = job.presetBadge || PRESETS[job.preset]?.badge || "MP3";
    } else if (job.status === "downloading" || job.status === "downloaded") {
      badge.className = "preset-badge web-tag";
      badge.textContent = "С сайта";
    } else {
      badge.className = "preset-badge";
      badge.textContent = job.presetBadge || PRESETS[job.preset]?.badge || "Баланс";
    }
    nameRow.appendChild(badge);
    info.appendChild(nameRow);

    const metaEl = document.createElement("div");
    metaEl.className = "job-meta";
    if (job.metadataSummary) {
      metaEl.textContent = job.metadataSummary;
    } else if (job.sourceURL && job.status === "downloading") {
      try {
        metaEl.textContent = new URL(job.sourceURL).hostname;
      } catch (_e) {
        metaEl.textContent = job.sourceURL;
      }
    } else if (job.originalSizeBytes) {
      metaEl.textContent = formatBytes(job.originalSizeBytes);
    } else {
      metaEl.textContent = (job.fileName.split(".").pop() || "VIDEO").toUpperCase();
    }
    info.appendChild(metaEl);

    top.appendChild(info);

    if (!isActiveStatus(job.status)) {
      const rmBtn = document.createElement("button");
      rmBtn.className = "remove-btn";
      rmBtn.title = "Убрать из списка";
      rmBtn.textContent = "×";
      rmBtn.addEventListener("click", () => removeJob(job.id));
      top.appendChild(rmBtn);
    }

    card.appendChild(top);

    // Status body
    if (job.status === "uploading") {
      const pct = Math.round((job.uploadFraction || 0) * 100);
      card.appendChild(buildProgressBlock(pct, `Передача в FFmpeg… ${pct}%`, false, () => cancelJob(job.id)));
    } else if (job.status === "queued") {
      card.appendChild(buildProgressBlock(0, "В очереди…", true, () => cancelJob(job.id)));
    } else if (job.status === "downloading") {
      const pct = Math.round((job.fraction || 0) * 100);
      let label;
      if (job.statusDetail) {
        label = job.statusDetail;
      } else if (pct > 0) {
        const parts = [`<strong>Скачивание ${pct}%</strong>`];
        if (job.downloadSpeedText) parts.push(job.downloadSpeedText);
        if (job.etaText) parts.push(`ETA ${job.etaText}`);
        label = parts.join(" · ");
      } else {
        label = "Поиск потока видео…";
      }
      card.appendChild(buildProgressBlock(pct, label, pct === 0 && !job.statusDetail, () => cancelJob(job.id), true));
    } else if (job.status === "probing") {
      card.appendChild(buildProgressBlock(0, "Чтение метаданных…", true, () => cancelJob(job.id)));
    } else if (job.status === "compressing") {
      const pct = Math.round((job.fraction || 0) * 100);
      const outExt = (PRESETS[job.preset]?.ext || "mp4").toUpperCase();
      let label;
      if (job.isFinalizing) {
        label = `<strong>99%</strong> · Финализация ${outExt}…`;
      } else {
        const parts = [`<strong>${pct}%</strong>`];
        if (job.etaText) parts.push(`осталось ${job.etaText}`);
        if (job.speed && job.speed > 0.05) parts.push(`${job.speed.toFixed(1)}×`);
        label = parts.join(" · ");
      }
      card.appendChild(buildProgressBlock(pct, label, false, () => cancelJob(job.id), true));
    } else if (job.status === "downloaded") {
      const row = document.createElement("div");
      row.className = "result-row";

      const stats = document.createElement("div");
      stats.className = "result-stats";

      const sizeEl = document.createElement("span");
      sizeEl.textContent = job.originalSizeText || formatBytes(job.originalSizeBytes || 0);
      stats.appendChild(sizeEl);

      const pill = document.createElement("span");
      pill.className = "change-pill " + (jobIsAudio ? "saved" : "dl");
      pill.textContent = jobIsAudio ? (PRESETS[job.preset]?.badge || "Аудио") : "Скачано";
      stats.appendChild(pill);
      row.appendChild(stats);

      const actions = document.createElement("div");
      actions.className = "result-actions";

      if (job.canCompress) {
        const compBtn = document.createElement("button");
        compBtn.className = "btn btn-accent-soft btn-sm";
        const curAudio = isAudioPreset(selectedPreset);
        compBtn.textContent = curAudio ? `В ${PRESETS[selectedPreset].badge}` : "Сжать";
        compBtn.title = curAudio
          ? `Извлечь только звук (${PRESETS[selectedPreset].badge}) из скачанного видео`
          : `Сжать скачанный файл пресетом «${PRESETS[selectedPreset].title}»`;
        compBtn.addEventListener("click", () => compressDownloadedJob(job.id));
        actions.appendChild(compBtn);
      }

      const isCopied = copiedJobIds.has(job.id);
      const showCopied = isCopied || Boolean(job.autoCopied);
      const copyBtn = document.createElement("button");
      copyBtn.className = "btn btn-secondary btn-sm" + (showCopied ? " btn-copied" : "");
      copyBtn.textContent = isCopied ? "✓ Скопировано" : (job.autoCopied ? "✓ В буфере" : "Копировать");
      copyBtn.title = "Файл можно сразу вставить по ⌘V в Telegram, Notion, Finder (нажмите, чтобы скопировать снова)";
      copyBtn.addEventListener("click", () => copyJobFile(job.id));
      actions.appendChild(copyBtn);

      const finderBtn = document.createElement("button");
      finderBtn.className = "btn btn-secondary btn-sm";
      finderBtn.textContent = "Finder";
      finderBtn.title = "Показать скачанный файл в Finder";
      finderBtn.addEventListener("click", () => revealJobFile(job.id));
      actions.appendChild(finderBtn);

      row.appendChild(actions);
      card.appendChild(row);
    } else if (job.status === "completed") {
      const row = document.createElement("div");
      row.className = "result-row";

      const stats = document.createElement("div");
      stats.className = "result-stats";

      const sizes = document.createElement("span");
      const fromText = job.originalSizeText || formatBytes(job.originalSizeBytes || 0);
      const toText = job.compressedSizeText || formatBytes(job.compressedSizeBytes || 0);
      sizes.textContent = `${fromText} → ${toText}`;
      stats.appendChild(sizes);

      const pill = document.createElement("span");
      const pct = job.reductionPercentage || 0;
      pill.className = "change-pill " + (pct > 0 ? "saved" : pct < 0 ? "larger" : "neutral");
      pill.textContent = job.changeBadge || "0%";
      stats.appendChild(pill);
      row.appendChild(stats);

      const actions = document.createElement("div");
      actions.className = "result-actions";

      if (job.kind === "intercept") {
        const sent = document.createElement("span");
        sent.className = "footer-meta";
        sent.textContent = "Передано на сайт";
        actions.appendChild(sent);
      } else {
        const isCopied = copiedJobIds.has(job.id);
        const showCopied = isCopied || Boolean(job.autoCopied);
        const copyBtn = document.createElement("button");
        copyBtn.className = "btn btn-secondary btn-sm" + (showCopied ? " btn-copied" : "");
        copyBtn.textContent = isCopied ? "✓ Скопировано" : (job.autoCopied ? "✓ В буфере" : "Копировать");
        copyBtn.title = "Скопировать готовый MP4 в буфер обмена (⌘V)";
        copyBtn.addEventListener("click", () => copyJobFile(job.id));
        actions.appendChild(copyBtn);

        const finderBtn = document.createElement("button");
        finderBtn.className = "btn btn-secondary btn-sm";
        finderBtn.textContent = "В Finder";
        finderBtn.title = "Показать готовый файл в Finder";
        finderBtn.addEventListener("click", () => revealJobFile(job.id));
        actions.appendChild(finderBtn);
      }

      row.appendChild(actions);
      card.appendChild(row);
    } else if (job.status === "cancelled") {
      const txt = document.createElement("div");
      txt.className = "cancelled-text";
      txt.textContent = "Отменено";
      card.appendChild(txt);
    } else if (job.status === "failed") {
      const err = document.createElement("div");
      err.className = "error-text";
      err.textContent = job.errorMessage || "Ошибка обработки";
      card.appendChild(err);
    }

    return card;
  }

  function buildProgressBlock(percent, label, indeterminate, onCancel, isHTML = false) {
    const wrap = document.createElement("div");
    wrap.className = "progress-wrap";

    const track = document.createElement("div");
    track.className = "progress-track";
    const fill = document.createElement("div");
    fill.className = "progress-fill" + (indeterminate ? " indeterminate" : "");
    fill.style.width = `${Math.max(2, Math.min(100, percent))}%`;
    track.appendChild(fill);
    wrap.appendChild(track);

    const row = document.createElement("div");
    row.className = "progress-row";

    const text = document.createElement("span");
    text.className = "progress-text";
    if (isHTML) text.innerHTML = label;
    else text.textContent = label;
    row.appendChild(text);

    const cancelBtn = document.createElement("button");
    cancelBtn.className = "btn btn-secondary btn-sm";
    cancelBtn.textContent = "Отменить";
    cancelBtn.addEventListener("click", onCancel);
    row.appendChild(cancelBtn);

    wrap.appendChild(row);
    return wrap;
  }

  // MARK: - Event Listeners

  segBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      const p = btn.dataset.preset;
      setPreset(p === "audio" ? lastAudioPreset : p);
    });
  });

  audioFmtBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      setPreset(btn.dataset.audioPreset);
    });
  });

  timeStartInput.addEventListener("input", updateTimecodeControls);
  timeEndInput.addEventListener("input", updateTimecodeControls);
  timeClearBtn.addEventListener("click", () => {
    timeStartInput.value = "";
    timeEndInput.value = "";
    updateTimecodeControls();
  });

  [timeStartInput, timeEndInput].forEach((inputEl) => {
    inputEl.addEventListener("keydown", (ev) => {
      if (ev.key === "Enter") {
        ev.preventDefault();
        triggerWebDownload(urlInput.value.trim());
      }
    });
  });

  downloadTabBtn.addEventListener("click", () => triggerWebDownload(""));

  urlForm.addEventListener("submit", (ev) => {
    ev.preventDefault();
    if (urlInput.value.trim()) {
      triggerWebDownload(urlInput.value);
    }
  });

  autoCompressDlCheck.addEventListener("change", () => {
    autoCompressAfterDownload = autoCompressDlCheck.checked;
    if (chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ autoCompressAfterDownload });
    }
  });

  autoCopyToggle.addEventListener("change", () => {
    autoCopyToClipboard = autoCopyToggle.checked;
    if (chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ autoCopyToClipboard });
    }
    apiFetch("/api/settings", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ autoCopyToClipboard })
    }).catch(() => {});
  });

  autoInterceptToggle.addEventListener("change", () => {
    autoCompressUploads = autoInterceptToggle.checked;
    if (chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ autoCompressUploads });
    }
  });

  function openFilePicker() {
    // Inside a Chrome toolbar popup on macOS, <input type="file"> closes the popup before returning files.
    // Delegate to SlimVidBridge's native macOS NSOpenPanel instead so files compress immediately from disk!
    if (!isTabMode && bridgeConnected && bridgeReady) {
      apiFetch("/api/pick-files", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ preset: selectedPreset })
      }).catch(() => {
        showBanner("Не удалось открыть выбор файлов.", "err");
      });
      return;
    }
    fileInput.click();
  }

  siteExcludeBtn.addEventListener("click", () => {
    if (!activeTabHost) return;
    if (excludedHosts.includes(activeTabHost)) {
      excludedHosts = excludedHosts.filter((h) => h !== activeTabHost);
    } else {
      excludedHosts = [...excludedHosts, activeTabHost];
    }
    if (chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ excludedHosts });
    }
    updateSiteExcludePill();
  });

  openTabBtn.addEventListener("click", () => {
    if (chrome.runtime && chrome.runtime.sendMessage) {
      chrome.runtime.sendMessage({ type: "OPEN_FULL_TAB" });
    }
  });

  bannerClose.addEventListener("click", () => bannerEl.classList.add("hidden"));
  retryConnectBtn.addEventListener("click", () => checkHealthAndConnect());

  pickFilesBtn.addEventListener("click", openFilePicker);
  addMoreBtn.addEventListener("click", openFilePicker);
  clearBtn.addEventListener("click", () => clearFinished());

  fileInput.addEventListener("change", () => {
    if (fileInput.files && fileInput.files.length > 0) {
      enqueueFiles(fileInput.files);
      fileInput.value = "";
    }
  });

  // Whole-window Drag & Drop
  window.addEventListener("dragenter", (ev) => {
    if (!ev.dataTransfer || !Array.from(ev.dataTransfer.types || []).includes("Files")) return;
    ev.preventDefault();
    dragDepth += 1;
    dropOverlay.classList.remove("hidden");
  });

  window.addEventListener("dragover", (ev) => {
    if (!ev.dataTransfer || !Array.from(ev.dataTransfer.types || []).includes("Files")) return;
    ev.preventDefault();
    ev.dataTransfer.dropEffect = "copy";
  });

  window.addEventListener("dragleave", (ev) => {
    if (!ev.dataTransfer || !Array.from(ev.dataTransfer.types || []).includes("Files")) return;
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) dropOverlay.classList.add("hidden");
  });

  window.addEventListener("drop", (ev) => {
    ev.preventDefault();
    dragDepth = 0;
    dropOverlay.classList.add("hidden");
    if (ev.dataTransfer && ev.dataTransfer.files && ev.dataTransfer.files.length > 0) {
      enqueueFiles(ev.dataTransfer.files);
    }
  });

  // Keyboard shortcuts inside Side Panel
  window.addEventListener("keydown", (ev) => {
    if (!(ev.metaKey || ev.ctrlKey)) return;
    if (ev.key === "1") {
      ev.preventDefault();
      setPreset("balanced");
    } else if (ev.key === "2") {
      ev.preventDefault();
      setPreset("maxQuality");
    } else if (ev.key === "3") {
      ev.preventDefault();
      setPreset("webLightweight");
    } else if (ev.key === "4") {
      ev.preventDefault();
      setPreset("audioMP3");
    } else if (ev.key === "5") {
      ev.preventDefault();
      setPreset("audioM4A");
    } else if (ev.key.toLowerCase() === "o") {
      ev.preventDefault();
      if (!pickFilesBtn.disabled) openFilePicker();
    } else if (ev.key.toLowerCase() === "k") {
      ev.preventDefault();
      clearFinished();
    }
  });

  // Start
  refreshActiveTabHost();
  checkHealthAndConnect();
})();
