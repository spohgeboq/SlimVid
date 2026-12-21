(() => {
  "use strict";

  const CFG = globalThis.SLIMVID_BRIDGE_CONFIG || {
    baseUrl: "http://127.0.0.1:17842",
    token: ""
  };

  const SUPPORTED_VIDEO_EXTS = new Set(["mov", "mp4", "m4v", "mkv", "webm"]);
  const SUPPORTED_IMAGE_EXTS = new Set(["png", "jpg", "jpeg", "webp", "heic", "heif", "bmp", "tiff", "tif", "avif"]);

  const IMAGE_PRESETS = {
    upscale2x: {
      title: "Апскейл 2×",
      badge: "AI 2×",
      isUpscale: true,
      subtitle: "AI-увеличение 2× · чёткие детали без мыла"
    },
    upscale4x: {
      title: "Апскейл 4×",
      badge: "AI 4×",
      isUpscale: true,
      subtitle: "AI-увеличение 4× · максимум резкости и текстур"
    },
    removeBackground: {
      title: "Без фона",
      badge: "Без фона",
      isUpscale: false,
      subtitle: "Apple Vision · прозрачный PNG за секунду"
    },
    compressImage: {
      title: "Сжать",
      badge: "Сжатие",
      isUpscale: false,
      subtitle: "Лёгкий вес · чёткий текст и цвета без потерь на глаз"
    }
  };

  const IMAGE_MODELS = {
    photo: { title: "Фото", desc: "UltraSharp 4×" },
    artUI: { title: "Арт·UI", desc: "Digital Art 4×" }
  };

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
  const modeBtns = Array.from(document.querySelectorAll(".mode-btn"));
  const videoControls = document.getElementById("video-controls");
  const photoControls = document.getElementById("photo-controls");
  const segBtns = Array.from(document.querySelectorAll(".seg-btn"));
  const photoSegBtns = Array.from(document.querySelectorAll(".photo-seg-btn"));
  const photoPresetSubtitle = document.getElementById("photo-preset-subtitle");
  const photoModelToggle = document.getElementById("photo-model-toggle");
  const photoModelBtns = Array.from(document.querySelectorAll(".model-btn"));
  const pasteImageBtn = document.getElementById("paste-image-btn");
  const imageUrlForm = document.getElementById("image-url-form");
  const imageUrlInput = document.getElementById("image-url-input");
  const imageUrlSubmitBtn = document.getElementById("image-url-submit-btn");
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
  const timeSmartRow = document.getElementById("time-smart-row");
  const smartFromNowBtn = document.getElementById("smart-from-now");
  const smartPlus30Btn = document.getElementById("smart-plus-30");
  const smartToNowBtn = document.getElementById("smart-to-now");
  const playerClockEl = document.getElementById("player-clock");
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
  const emptySub = document.getElementById("empty-sub");
  const emptyHint = document.getElementById("empty-hint");
  const queueState = document.getElementById("queue-state");
  const pickFilesBtn = document.getElementById("pick-files-btn");
  const addMoreBtn = document.getElementById("add-more-btn");
  const toolbarHint = document.getElementById("toolbar-hint");
  const queueCounter = document.getElementById("queue-counter");
  const jobListEl = document.getElementById("job-list");
  const outputDirLabel = document.getElementById("output-dir-label");
  const savedTotalEl = document.getElementById("saved-total");
  const clearBtn = document.getElementById("clear-btn");
  const dropOverlay = document.getElementById("drop-overlay");
  const dropOverlayTitle = document.getElementById("drop-overlay-title");
  const dropOverlayPreset = document.getElementById("drop-overlay-preset");
  const fileInput = document.getElementById("file-input");

  // Compare Modal DOM
  const compareModal = document.getElementById("compare-modal");
  const compareTitle = document.getElementById("compare-title");
  const compareSub = document.getElementById("compare-sub");
  const compareZoomBtn = document.getElementById("compare-zoom-btn");
  const compareCloseBtn = document.getElementById("compare-close-btn");
  const compareCanvas = document.getElementById("compare-canvas");
  const compareAfterImg = document.getElementById("compare-after-img");
  const compareBeforeImg = document.getElementById("compare-before-img");
  const compareDivider = document.getElementById("compare-divider");
  const compareLabelBefore = document.getElementById("compare-label-before");
  const compareLabelAfter = document.getElementById("compare-label-after");
  const compareRange = document.getElementById("compare-range");
  const compareCopyBtn = document.getElementById("compare-copy-btn");
  const compareFinderBtn = document.getElementById("compare-finder-btn");

  // State
  let activeMode = "video"; // video | image
  let selectedPreset = "balanced";
  let selectedImagePreset = "upscale2x";
  let selectedImageModel = "photo";
  let lastAudioPreset = "audioMP3";
  let autoCompressAfterDownload = false;
  let autoCopyToClipboard = true;
  let autoCompressUploads = true;
  let excludedHosts = [];
  let activeTabHost = null;
  let activeTabUrl = null;
  let liveVideoState = null; // { currentTime, duration, paused, tabUrl }
  let liveVideoPollTimer = null;
  const isTabMode = new URLSearchParams(window.location.search).get("mode") === "tab";

  let bridgeConnected = false;
  let bridgeReady = false;
  let upscalerReady = false;
  let lastHealth = null;
  let compareJobId = null;
  let compareZoomed = false;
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
      [
        "activeMode",
        "selectedPreset",
        "selectedImagePreset",
        "selectedImageModel",
        "autoCompressAfterDownload",
        "autoCopyToClipboard",
        "autoCompressUploads",
        "excludedHosts"
      ],
      (res) => {
        if (!res) return;
        if (res.selectedPreset && PRESETS[res.selectedPreset]) {
          setPreset(res.selectedPreset, false);
        }
        if (res.selectedImagePreset && IMAGE_PRESETS[res.selectedImagePreset]) {
          setImagePreset(res.selectedImagePreset, false);
        }
        if (res.selectedImageModel && IMAGE_MODELS[res.selectedImageModel]) {
          setImageModel(res.selectedImageModel, false);
        }
        if (res.activeMode === "image" || res.activeMode === "video") {
          setMode(res.activeMode, false);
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
      if (changes.pendingTimeline && !changes.pendingTimeline.newValue) {
        // Cleared in background after a hotkey download — reset inputs right away!
        if (timeStartInput.value || timeEndInput.value) {
          timeStartInput.value = "";
          timeEndInput.value = "";
          updateTimecodeControls(false);
        }
      }
    });
  }

  function normalizeVideoIdentity(rawUrl) {
    if (!rawUrl || (!rawUrl.startsWith("http://") && !rawUrl.startsWith("https://"))) return "";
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

  function restorePendingTimelineForTab(tabUrl) {
    if (!chrome.storage || !chrome.storage.local) return;
    chrome.storage.local.get(["pendingTimeline"], (res) => {
      const tl = res?.pendingTimeline;
      if (!tl || (!tl.start && !tl.end)) return;
      if (tl.savedAt && Date.now() - tl.savedAt > 30 * 60 * 1000) {
        chrome.storage.local.remove("pendingTimeline");
        return;
      }
      const savedId = normalizeVideoIdentity(tl.tabUrl || "");
      const currentId = normalizeVideoIdentity(tabUrl || "");
      if (savedId && currentId && savedId !== currentId) {
        // User switched to another video — do not leak previous video's timeline!
        chrome.storage.local.remove("pendingTimeline");
        timeStartInput.value = "";
        timeEndInput.value = "";
        updateTimecodeControls(false);
        return;
      }
      if (!timeStartInput.value && !timeEndInput.value) {
        timeStartInput.value = tl.start || "";
        timeEndInput.value = tl.end || "";
        updateTimecodeControls(false);
      }
    });
  }

  function persistPendingTimeline() {
    if (!chrome.storage || !chrome.storage.local) return;
    const start = timeStartInput.value.trim();
    const end = timeEndInput.value.trim();
    if (!start && !end) {
      chrome.storage.local.remove("pendingTimeline");
      return;
    }
    chrome.storage.local.set({
      pendingTimeline: {
        start,
        end,
        tabUrl: activeTabUrl || "",
        savedAt: Date.now()
      }
    });
  }

  function clearTimeline(persist = true) {
    timeStartInput.value = "";
    timeEndInput.value = "";
    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.remove("pendingTimeline");
    }
    updateTimecodeControls(false);
  }

  function refreshActiveVideoState() {
    if (!chrome.runtime || !chrome.runtime.sendMessage) return;
    chrome.runtime.sendMessage({ type: "GET_ACTIVE_VIDEO_STATE" }, (res) => {
      if (chrome.runtime.lastError || !res || !res.ok) {
        liveVideoState = null;
        timeSmartRow.classList.add("hidden");
        return;
      }
      liveVideoState = res;
      const curStr = formatClockSeconds(res.currentTime || 0);
      smartFromNowBtn.textContent = `От ${curStr}`;
      smartToNowBtn.textContent = `До ${curStr}`;
      if (res.duration && isFinite(res.duration)) {
        playerClockEl.textContent = `${curStr} / ${formatClockSeconds(res.duration)}`;
      } else {
        playerClockEl.textContent = curStr;
      }
      timeSmartRow.classList.remove("hidden");
    });
  }

  function refreshActiveTabHost() {
    if (!chrome.runtime || !chrome.runtime.sendMessage) return;
    chrome.runtime.sendMessage({ type: "GET_TARGET_WEB_TAB" }, (tab) => {
      const urlStr = tab?.url || "";
      const prevId = normalizeVideoIdentity(activeTabUrl || "");
      const nextId = normalizeVideoIdentity(urlStr);
      if (urlStr.startsWith("http://") || urlStr.startsWith("https://")) {
        activeTabUrl = urlStr;
        try {
          activeTabHost = new URL(urlStr).hostname;
          downloadTabBtn.title = `Скачать видео с ${activeTabHost} (${tab.title || ""}) · ⌥⇧S`;
        } catch (_e) {
          activeTabHost = null;
        }
        if (prevId && nextId && prevId !== nextId) {
          // Video changed while popup/tab was open — reset timeline automatically!
          clearTimeline(true);
        } else {
          restorePendingTimelineForTab(urlStr);
        }
      } else {
        activeTabHost = null;
        activeTabUrl = null;
        downloadTabBtn.title = "Скачать видео с текущей вкладки (⌥⇧S)";
      }
      updateSiteExcludePill();
      refreshActiveVideoState();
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

  function setMode(mode, persist = true) {
    if (mode !== "video" && mode !== "image") return;
    activeMode = mode;

    modeBtns.forEach((btn) => {
      const isAct = btn.dataset.mode === mode;
      btn.classList.toggle("active", isAct);
      btn.setAttribute("aria-selected", isAct ? "true" : "false");
    });

    videoControls.classList.toggle("hidden", mode !== "video");
    photoControls.classList.toggle("hidden", mode !== "image");
    updateModeCopy();
    updateStatusBadgeFromHealth();

    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ activeMode: mode });
    }
    render();
  }

  function setImagePreset(key, persist = true) {
    if (!IMAGE_PRESETS[key]) return;
    selectedImagePreset = key;
    const info = IMAGE_PRESETS[key];

    photoSegBtns.forEach((btn) => {
      const active = btn.dataset.imagePreset === key;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-selected", active ? "true" : "false");
    });

    photoModelToggle.classList.toggle("hidden", !info.isUpscale);
    photoPresetSubtitle.textContent = info.subtitle;
    updateModeCopy();

    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ selectedImagePreset: key });
    }
  }

  function setImageModel(modelKey, persist = true) {
    if (!IMAGE_MODELS[modelKey]) return;
    selectedImageModel = modelKey;
    photoModelBtns.forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.model === modelKey);
    });
    updateModeCopy();

    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ selectedImageModel: modelKey });
    }
  }

  function updateModeCopy() {
    if (activeMode === "image") {
      const pInfo = IMAGE_PRESETS[selectedImagePreset];
      const mInfo = IMAGE_MODELS[selectedImageModel];
      emptyTitle.textContent = "Перетащите фото или нажмите ⌘V";
      emptySub.textContent = "PNG, JPG, WEBP, HEIC · AI 2×/4×, удаление фона, сжатие";
      pickFilesBtn.textContent = "Выбрать фото…";
      addMoreBtn.textContent = "+ Фото…";
      toolbarHint.textContent = "или перетащите / ⌘V";
      emptyHint.innerHTML =
        "<strong>ПКМ по картинке</strong> на любом сайте → улучшить 2×/4×.<br />Результат сразу в буфере <strong>⌘V</strong> и в <code>~/Downloads</code>.";
      dropOverlayTitle.textContent = `Отпустите: ${pInfo.title}`;
      dropOverlayPreset.textContent = pInfo.isUpscale
        ? `${pInfo.title} · модель ${mInfo.title} (${mInfo.desc})`
        : pInfo.subtitle;
    } else {
      const info = PRESETS[selectedPreset];
      const audioMode = isAudioPreset(selectedPreset);
      emptyTitle.textContent = audioMode ? `Вытащить звук (${info.badge})` : "Перетащите видео сюда";
      emptySub.textContent = "MOV, MP4, M4V, MKV, WEBM · видео и звук";
      pickFilesBtn.textContent = "Выбрать файлы…";
      addMoreBtn.textContent = "+ Файлы…";
      toolbarHint.textContent = "или перетащите ещё";
      emptyHint.innerHTML =
        "<strong>⌥⇧S</strong> скачать · <strong>⌥⇧C</strong> сжать · отрезок по таймкодам.<br />Отправка в Telegram / Notion сжимается на лету.";
      if (audioMode) {
        dropOverlayTitle.textContent = `Отпустите, чтобы извлечь ${info.badge}`;
        dropOverlayPreset.textContent = `Только звук · ${info.badge} 192 kbps`;
      } else {
        dropOverlayTitle.textContent = "Отпустите, чтобы сжать";
        dropOverlayPreset.textContent = `Пресет: ${info.title} · CRF ${info.crf}`;
      }
    }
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
      autoCompressDlCheck.disabled = true;
      autoCompressDlRow.classList.add("is-disabled");
      autoCompressDlLabel.textContent = `Скачает сразу аудио (${info.badge})`;
    } else {
      autoCompressDlCheck.disabled = false;
      autoCompressDlRow.classList.remove("is-disabled");
      autoCompressDlLabel.textContent = "Сжимать сразу после скачивания";
    }

    updateModeCopy();
    updateDownloadButtonLabel();

    if (persist && chrome.storage && chrome.storage.local) {
      chrome.storage.local.set({ selectedPreset: key });
    }
    render();
  }

  // MARK: - Smart Natural-Language Timecode Parser

  function formatClockSeconds(seconds) {
    const whole = Math.max(0, Math.floor(seconds));
    const h = Math.floor(whole / 3600);
    const m = Math.floor((whole % 3600) / 60);
    const s = whole % 60;
    const pad = (n) => String(n).padStart(2, "0");
    return h > 0 ? `${pad(h)}:${pad(m)}:${pad(s)}` : `${pad(m)}:${pad(s)}`;
  }

  function formatShortDuration(seconds) {
    const whole = Math.max(1, Math.round(seconds));
    if (whole < 60) return `${whole} сек`;
    const m = Math.floor(whole / 60);
    const s = whole % 60;
    if (m < 60) return s === 0 ? `${m} мин` : `${m}м ${s}с`;
    const h = Math.floor(m / 60);
    const rm = m % 60;
    return rm === 0 ? `${h}ч` : `${h}ч ${rm}м`;
  }

  function splitSmartRange(raw) {
    let text = (raw || "").trim();
    if (!text) return null;
    text = text.replace(/^(?:от|с|from)\s+/i, "").trim();
    const match = text.match(/^(.+?)\s*(?:–|—|-|\s+до\s+|\s+по\s+|\s+to\s+)\s*(.+)$/i);
    if (!match) return null;
    const left = match[1].trim();
    const right = match[2].trim();
    if (!left || !right) return null;
    return [left, right];
  }

  function parseSingleSmartTimecode(raw) {
    const trimmed = (raw || "").trim().toLowerCase();
    if (!trimmed) return null;

    // 1) Units: "1ч 2м 30с", "1м 15с", "1m15s", "45с", "2м"
    if (/[чмcсhms]/.test(trimmed)) {
      const re = /(\d+(?:[.,]\d+)?)\s*(ч|h|час\w*|м|m|мин\w*|с|c|s|сек\w*)/g;
      let total = 0;
      let matched = false;
      let m;
      while ((m = re.exec(trimmed)) !== null) {
        matched = true;
        const val = parseFloat(m[1].replace(",", "."));
        if (!isFinite(val) || val < 0) return NaN;
        const u = m[2];
        if (u.startsWith("ч") || u.startsWith("h")) total += val * 3600;
        else if (u.startsWith("м") || u.startsWith("m")) total += val * 60;
        else total += val;
      }
      if (matched) return total;
    }

    // 2) Dot/comma/semicolon/space friendly separators ("1.15" -> "1:15", "1 15" -> "1:15")
    let norm = trimmed.replace(/;/g, ":");
    if (!norm.includes(":")) {
      const sp = norm.split(/\s+/).filter(Boolean);
      if ((sp.length === 2 || sp.length === 3) && sp.every((p) => /^\d+$/.test(p))) {
        norm = sp.join(":");
      } else {
        const dotMatch = norm.match(/^(\d+)[.,](\d{2})$/);
        if (dotMatch && parseInt(dotMatch[2], 10) < 60) {
          norm = `${dotMatch[1]}:${dotMatch[2]}`;
        } else {
          norm = norm.replace(",", ".");
        }
      }
    } else {
      norm = norm.replace(",", ".");
    }

    const parts = norm.split(":");
    if (parts.length < 1 || parts.length > 3 || parts.some((p) => !p)) return NaN;

    if (parts.length === 1) {
      if (!/^\d+(?:\.\d+)?$/.test(parts[0])) return NaN;
      return parseFloat(parts[0]);
    }
    if (parts.length === 2) {
      if (!/^\d+$/.test(parts[0]) || !/^\d+(?:\.\d+)?$/.test(parts[1])) return NaN;
      const sec = parseFloat(parts[1]);
      if (sec >= 60) return NaN;
      return parseInt(parts[0], 10) * 60 + sec;
    }
    if (!/^\d+$/.test(parts[0]) || !/^\d+$/.test(parts[1]) || !/^\d+(?:\.\d+)?$/.test(parts[2])) return NaN;
    const min = parseInt(parts[1], 10);
    const sec = parseFloat(parts[2]);
    if (min >= 60 || sec >= 60) return NaN;
    return parseInt(parts[0], 10) * 3600 + min * 60 + sec;
  }

  function evaluateTimelineState() {
    let rawStart = timeStartInput.value.trim();
    let rawEnd = timeEndInput.value.trim();
    if (!rawStart && !rawEnd) {
      return { active: false, valid: true, startSec: null, endSec: null, startStr: null, endStr: null };
    }

    if (!rawEnd) {
      const pair = splitSmartRange(rawStart);
      if (pair) {
        rawStart = pair[0];
        rawEnd = pair[1];
      }
    } else if (!rawStart) {
      const pair = splitSmartRange(rawEnd);
      if (pair) {
        rawStart = pair[0];
        rawEnd = pair[1];
      }
    }

    let startSec = rawStart ? parseSingleSmartTimecode(rawStart) : null;
    let endSec = null;

    if (rawEnd) {
      if (rawEnd.startsWith("+")) {
        const delta = parseSingleSmartTimecode(rawEnd.slice(1));
        if (delta == null || Number.isNaN(delta) || delta <= 0) {
          return { active: true, valid: false };
        }
        endSec = (startSec || 0) + delta;
      } else {
        endSec = parseSingleSmartTimecode(rawEnd);
      }
    }

    if ((startSec != null && Number.isNaN(startSec)) || (endSec != null && Number.isNaN(endSec))) {
      return { active: true, valid: false };
    }

    if (startSec != null && endSec != null) {
      if (Math.abs(endSec - startSec) < 0.05) {
        return { active: true, valid: false };
      }
      if (endSec < startSec) {
        const tmp = startSec;
        startSec = endSec;
        endSec = tmp;
      }
    }

    if (endSec != null && endSec <= 0) {
      return { active: true, valid: false };
    }

    if ((startSec || 0) === 0 && endSec == null) {
      return { active: false, valid: true, startSec: null, endSec: null, startStr: null, endStr: null };
    }

    return {
      active: true,
      valid: true,
      startSec,
      endSec,
      startStr: formatClockSeconds(startSec || 0),
      endStr: endSec != null ? formatClockSeconds(endSec) : null
    };
  }

  function updateDownloadButtonLabel() {
    const info = PRESETS[selectedPreset];
    const audioMode = isAudioPreset(selectedPreset);
    const tl = evaluateTimelineState();
    if (audioMode) {
      downloadTabLabel.textContent = tl.active && tl.valid ? `${info.badge} отр.` : `Звук ${info.badge}`;
    } else {
      downloadTabLabel.textContent = tl.active && tl.valid ? "Отрезок" : "С вкладки";
    }
  }

  function updateTimecodeControls(shouldPersist = true) {
    // Auto-split pasted/typed combined range like "01:15-01:45" immediately into Start & End fields!
    if (timeStartInput.value.trim() && !timeEndInput.value.trim()) {
      const pair = splitSmartRange(timeStartInput.value);
      if (pair) {
        const s = parseSingleSmartTimecode(pair[0]);
        const e = pair[1].startsWith("+")
          ? (s || 0) + parseSingleSmartTimecode(pair[1].slice(1))
          : parseSingleSmartTimecode(pair[1]);
        if (s != null && !Number.isNaN(s) && e != null && !Number.isNaN(e)) {
          timeStartInput.value = formatClockSeconds(Math.min(s, e));
          timeEndInput.value = formatClockSeconds(Math.max(s, e));
        }
      }
    }

    const hasRaw = Boolean(timeStartInput.value.trim() || timeEndInput.value.trim());
    timeClearBtn.classList.toggle("hidden", !hasRaw);

    const tl = evaluateTimelineState();
    timeHint.classList.remove("hidden", "is-active", "is-error");
    if (!hasRaw || !tl.active) {
      timeHint.textContent = "весь ролик";
    } else if (!tl.valid) {
      timeHint.textContent = "формат ММ:СС";
      timeHint.classList.add("is-error");
    } else if (tl.endSec != null) {
      const dur = Math.max(1, tl.endSec - (tl.startSec || 0));
      timeHint.textContent = `✂ ${formatShortDuration(dur)}`;
      timeHint.classList.add("is-active");
    } else {
      timeHint.textContent = `✂ с ${tl.startStr}`;
      timeHint.classList.add("is-active");
    }

    updateDownloadButtonLabel();
    if (shouldPersist) {
      persistPendingTimeline();
    }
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
      status === "compressing" ||
      status === "processing"
    );
  }

  // MARK: - Bridge Connection & SSE

  async function apiFetch(path, options = {}) {
    const headers = Object.assign({}, options.headers || {}, {
      "X-SlimVid-Token": CFG.token
    });
    return fetch(`${CFG.baseUrl}${path}`, Object.assign({}, options, { headers }));
  }

  function updateStatusBadgeFromHealth() {
    if (!bridgeConnected || !lastHealth) return;
    if (activeMode === "image") {
      if (lastHealth.upscalerReady) {
        const models = (lastHealth.upscalerModels || []).join(", ");
        setStatus("ready", "AI готов", `upscayl-bin (Metal GPU) · модели: ${models} · Apple Vision`);
      } else {
        setStatus("error", "Нет AI-движка", lastHealth.upscalerError || "Запустите ./scripts/build_app.sh");
      }
      return;
    }
    if (lastHealth.ffmpegReady) {
      const tipParts = [lastHealth.ffmpegPath || ""];
      if (lastHealth.ytDlpVersion) tipParts.push(lastHealth.ytDlpVersion);
      else tipParts.push("yt-dlp не установлен (brew install yt-dlp)");
      setStatus("ready", lastHealth.ffmpegVersion || "FFmpeg готов", tipParts.filter(Boolean).join(" · "));
    } else {
      setStatus("error", "Нет FFmpeg", lastHealth.error || "");
    }
  }

  async function checkHealthAndConnect() {
    setStatus("connecting", "Подключение…");
    try {
      const resp = await apiFetch("/api/health");
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const health = await resp.json();
      lastHealth = health;
      bridgeConnected = true;
      bridgeReady = Boolean(health.ffmpegReady);
      upscalerReady = Boolean(health.upscalerReady);

      if (health.outputDirectory) {
        const shortDir = health.outputDirectory.replace(/^\/Users\/[^/]+/, "~");
        outputDirLabel.textContent = shortDir;
        outputDirLabel.title = `Папка сохранения: ${health.outputDirectory}`;
      }

      updateStatusBadgeFromHealth();
      if (health.ffmpegReady || health.upscalerReady) {
        offlineBanner.classList.add("hidden");
      } else {
        showBanner(health.error || "FFmpeg не найден на этом Mac.", "err");
        offlineBanner.classList.add("hidden");
      }

      setControlsEnabled(bridgeReady || upscalerReady);
      connectSSE();
    } catch (_err) {
      bridgeConnected = false;
      bridgeReady = false;
      upscalerReady = false;
      lastHealth = null;
      setStatus("error", "Мост не запущен");
      offlineBanner.classList.remove("hidden");
      setControlsEnabled(false);
      scheduleReconnect();
    }
  }

  function setControlsEnabled(enabled) {
    pickFilesBtn.disabled = !enabled;
    addMoreBtn.disabled = !enabled;
    downloadTabBtn.disabled = !bridgeReady;
    urlSubmitBtn.disabled = !bridgeReady;
    pasteImageBtn.disabled = !bridgeConnected;
    imageUrlSubmitBtn.disabled = !bridgeConnected;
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

    const tl = evaluateTimelineState();
    if (!tl.valid) {
      showBanner("Неверный таймкод. Примеры: 01:15, 1.15, 1м 15с, +30с или 01:15-01:45.", "warn");
      return;
    }

    const startTime = tl.active ? tl.startStr : null;
    const endTime = tl.active ? tl.endStr : null;

    downloadTabBtn.disabled = true;
    urlSubmitBtn.disabled = true;

    chrome.runtime.sendMessage(
      {
        type: "DOWNLOAD_ACTIVE_TAB",
        url: explicitUrl ? explicitUrl.trim() : "",
        autoCompress: autoCompressAfterDownload,
        preset: selectedPreset,
        startTime,
        endTime
      },
      (res) => {
        downloadTabBtn.disabled = !bridgeReady;
        urlSubmitBtn.disabled = !bridgeReady;
        if (!res || !res.ok) {
          showBanner(res?.error || "Не удалось начать скачивание с вкладки.", "err");
        } else {
          // Immediately reset timeline after kicking off this download so it NEVER affects the next video!
          clearTimeline(true);
          if (explicitUrl) {
            urlInput.value = "";
          }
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

  // MARK: - Enqueue Local Files (Videos + Images, Auto-Routing!)

  function extractImageThumbnail(file) {
    return new Promise((resolve) => {
      const objectUrl = URL.createObjectURL(file);
      const img = new Image();
      img.onload = () => {
        try {
          const canvas = document.createElement("canvas");
          const w = 112;
          const h = 78;
          canvas.width = w;
          canvas.height = h;
          const ctx = canvas.getContext("2d");
          const scale = Math.max(w / img.naturalWidth, h / img.naturalHeight);
          const sw = img.naturalWidth * scale;
          const sh = img.naturalHeight * scale;
          ctx.drawImage(img, (w - sw) / 2, (h - sh) / 2, sw, sh);
          URL.revokeObjectURL(objectUrl);
          resolve(canvas.toDataURL("image/jpeg", 0.78));
        } catch (_e) {
          URL.revokeObjectURL(objectUrl);
          resolve(null);
        }
      };
      img.onerror = () => {
        URL.revokeObjectURL(objectUrl);
        resolve(null);
      };
      img.src = objectUrl;
    });
  }

  function enqueueFiles(fileList) {
    if (!bridgeConnected) {
      showBanner("Сначала убедитесь, что локальный движок SlimVidBridge запущен.", "err");
      checkHealthAndConnect();
      return;
    }

    const files = Array.from(fileList || []);
    const videos = [];
    const images = [];
    let skipped = 0;

    for (const file of files) {
      const ext = (file.name.split(".").pop() || "").toLowerCase();
      if (SUPPORTED_VIDEO_EXTS.has(ext)) {
        videos.push(file);
      } else if (SUPPORTED_IMAGE_EXTS.has(ext) || (file.type && file.type.startsWith("image/"))) {
        images.push(file);
      } else {
        skipped += 1;
      }
    }

    if (videos.length === 0 && images.length === 0) {
      if (skipped > 0) {
        showBanner("Поддерживаются видео (MOV, MP4, MKV, WEBM) и фото (PNG, JPG, WEBP, HEIC).", "warn");
      }
      return;
    }

    // Smart auto-switch mode if user drops images while in Video mode (or videos while in Photo mode).
    if (images.length > 0 && videos.length === 0 && activeMode !== "image") {
      setMode("image");
    } else if (videos.length > 0 && images.length === 0 && activeMode !== "video") {
      setMode("video");
    }

    if (skipped > 0) {
      showBanner(`Добавлено: ${videos.length + images.length}. Пропущено неподдерживаемых: ${skipped}.`, "info");
    }

    if (countActiveJobs() === 0) batchCompleted = [];

    for (const file of videos) {
      uploadAndCompressFile(file, selectedPreset);
    }
    for (const file of images) {
      uploadAndProcessImage(file, selectedImagePreset, selectedImageModel);
    }
  }

  function uploadAndProcessImage(file, imagePreset, imageModel) {
    const tempId = `upload-img-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
    const fileName = file.name || "clipboard.png";
    const placeholder = {
      id: tempId,
      kind: "image",
      mediaType: "image",
      fileName,
      preset: imagePreset,
      presetBadge: IMAGE_PRESETS[imagePreset]?.badge || "AI 2×",
      imageModel,
      status: "uploading",
      uploadFraction: 0,
      originalSizeBytes: file.size,
      createdAt: Date.now() / 1000,
      xhr: null
    };

    uploadingJobs.set(tempId, placeholder);
    prevActiveCount = countActiveJobs();
    render();

    extractImageThumbnail(file).then((dataUrl) => {
      if (!dataUrl) return;
      thumbnails.set(tempId, dataUrl);
      if (placeholder.serverId) thumbnails.set(placeholder.serverId, dataUrl);
      render();
    });

    const xhr = new XMLHttpRequest();
    placeholder.xhr = xhr;

    xhr.open("POST", `${CFG.baseUrl}/api/image/process`, true);
    xhr.setRequestHeader("X-SlimVid-Token", CFG.token);
    xhr.setRequestHeader("X-File-Name", encodeURIComponent(fileName));
    xhr.setRequestHeader("X-Image-Preset", imagePreset);
    xhr.setRequestHeader("X-Image-Model", imageModel);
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
        let msg = `Ошибка передачи фото (${xhr.status})`;
        try {
          const errObj = JSON.parse(xhr.responseText);
          if (errObj.error) msg = errObj.error;
        } catch (_e) {}
        showBanner(`${fileName}: ${msg}`, "err");
      }
      prevActiveCount = countActiveJobs();
      render();
    };

    xhr.onerror = () => {
      uploadingJobs.delete(tempId);
      showBanner(`Не удалось передать «${fileName}» локальному движку.`, "err");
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

  async function triggerImageUrlProcess(rawUrl) {
    if (!bridgeConnected) {
      showBanner("Сначала убедитесь, что локальный движок SlimVidBridge запущен.", "err");
      checkHealthAndConnect();
      return;
    }
    const trimmed = (rawUrl || "").trim();
    if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
      showBanner("Введите корректную ссылку http:// или https:// на изображение.", "warn");
      return;
    }

    imageUrlSubmitBtn.disabled = true;
    chrome.runtime.sendMessage(
      {
        type: "PROCESS_IMAGE_URL",
        url: trimmed,
        preset: selectedImagePreset,
        model: selectedImageModel
      },
      (res) => {
        imageUrlSubmitBtn.disabled = !bridgeConnected;
        if (!res || !res.ok) {
          showBanner(res?.error || "Не удалось обработать фото по ссылке.", "err");
        } else {
          imageUrlInput.value = "";
        }
      }
    );
  }

  async function pasteImageFromClipboard() {
    if (!bridgeConnected) {
      showBanner("Сначала убедитесь, что локальный движок SlimVidBridge запущен.", "err");
      checkHealthAndConnect();
      return;
    }
    if (!navigator.clipboard || !navigator.clipboard.read) {
      showBanner("Нажмите ⌘V на клавиатуре, чтобы вставить картинку из буфера.", "info");
      return;
    }
    try {
      const items = await navigator.clipboard.read();
      for (const item of items) {
        const imgType = item.types.find((t) => t.startsWith("image/"));
        if (imgType) {
          const blob = await item.getType(imgType);
          const ext = imgType.includes("jpeg") ? "jpg" : imgType.includes("webp") ? "webp" : "png";
          const file = new File([blob], `clipboard_${Date.now()}.${ext}`, { type: imgType });
          setMode("image");
          uploadAndProcessImage(file, selectedImagePreset, selectedImageModel);
          return;
        }
      }
      showBanner("В буфере обмена нет картинки. Скопируйте фото или сделайте скриншот и нажмите ⌘V.", "warn");
    } catch (_e) {
      showBanner("Нажмите ⌘V на клавиатуре, чтобы вставить картинку из буфера.", "info");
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
      if (
        j.status === "completed" &&
        j.originalSizeBytes &&
        j.compressedSizeBytes &&
        (j.mediaType !== "image" || j.preset === "compressImage")
      ) {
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
    const isImageJob = job.mediaType === "image";
    thumb.className = "thumb" + (isImageJob && job.preset === "removeBackground" ? " checkerboard" : "");
    const thumbData = thumbnails.get(job.id);
    const jobIsAudio = !isImageJob && isAudioPreset(job.preset);
    if (isImageJob && job.status === "completed") {
      const img = document.createElement("img");
      img.src = `${CFG.baseUrl}/api/jobs/${encodeURIComponent(job.id)}/preview?token=${encodeURIComponent(CFG.token)}`;
      img.alt = "";
      thumb.appendChild(img);
    } else if (thumbData && !jobIsAudio) {
      const img = document.createElement("img");
      img.src = thumbData;
      img.alt = "";
      thumb.appendChild(img);
    } else if (isImageJob) {
      thumb.innerHTML = `<svg width="18" height="18" viewBox="0 0 24 24" fill="none"><rect x="3" y="4" width="18" height="16" rx="2.5" stroke="currentColor" stroke-width="1.8"/><circle cx="9" cy="9.5" r="1.6" fill="currentColor"/><path d="M4.5 17.5L9.5 12.5L13 15.8L16 13L19.5 17.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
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
    if (isImageJob) {
      badge.className = "preset-badge ai-tag";
      badge.textContent = job.presetBadge || IMAGE_PRESETS[job.preset]?.badge || "AI";
    } else if (job.kind === "intercept") {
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
      const targetName = isImageJob ? "AI-движок" : "FFmpeg";
      card.appendChild(buildProgressBlock(pct, `Передача в ${targetName}… ${pct}%`, false, () => cancelJob(job.id)));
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
        label = isImageJob ? "Загрузка картинки…" : "Поиск потока видео…";
      }
      card.appendChild(buildProgressBlock(pct, label, pct === 0 && !job.statusDetail, () => cancelJob(job.id), true));
    } else if (job.status === "processing") {
      const pct = Math.round((job.fraction || 0) * 100);
      const label = job.statusDetail || `Обработка… ${pct}%`;
      card.appendChild(buildProgressBlock(pct, label, pct <= 8, () => cancelJob(job.id)));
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
      const pill = document.createElement("span");

      if (isImageJob) {
        if (job.preset === "upscale2x" || job.preset === "upscale4x") {
          sizes.textContent = `${job.originalDimensions || ""} → ${job.outputDimensions || ""}`;
          pill.className = "change-pill saved";
          pill.textContent = job.changeBadge || "AI";
        } else if (job.preset === "removeBackground") {
          sizes.textContent = `${job.outputDimensions || ""} · ${job.compressedSizeText || ""}`;
          pill.className = "change-pill saved";
          pill.textContent = "PNG";
        } else {
          const fromText = job.originalSizeText || formatBytes(job.originalSizeBytes || 0);
          const toText = job.compressedSizeText || formatBytes(job.compressedSizeBytes || 0);
          sizes.textContent = `${fromText} → ${toText}`;
          const pct = job.reductionPercentage || 0;
          pill.className = "change-pill " + (pct > 0 ? "saved" : pct < 0 ? "larger" : "neutral");
          pill.textContent = job.changeBadge || "0%";
        }
      } else {
        const fromText = job.originalSizeText || formatBytes(job.originalSizeBytes || 0);
        const toText = job.compressedSizeText || formatBytes(job.compressedSizeBytes || 0);
        sizes.textContent = `${fromText} → ${toText}`;
        const pct = job.reductionPercentage || 0;
        pill.className = "change-pill " + (pct > 0 ? "saved" : pct < 0 ? "larger" : "neutral");
        pill.textContent = job.changeBadge || "0%";
      }

      stats.appendChild(sizes);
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
        if (isImageJob && job.canCompare) {
          const cmpBtn = document.createElement("button");
          cmpBtn.className = "btn btn-accent-soft btn-sm";
          cmpBtn.textContent = "До/После";
          cmpBtn.title = "Сравнить оригинал и результат ползунком";
          cmpBtn.addEventListener("click", () => openCompareModal(job));
          actions.appendChild(cmpBtn);
        }

        const isCopied = copiedJobIds.has(job.id);
        const showCopied = isCopied || Boolean(job.autoCopied);
        const copyBtn = document.createElement("button");
        copyBtn.className = "btn btn-secondary btn-sm" + (showCopied ? " btn-copied" : "");
        copyBtn.textContent = isCopied ? "✓ Скопировано" : (job.autoCopied ? "✓ В буфере" : "Копировать");
        copyBtn.title = "Скопировать готовый файл в буфер обмена (⌘V)";
        copyBtn.addEventListener("click", () => copyJobFile(job.id));
        actions.appendChild(copyBtn);

        const finderBtn = document.createElement("button");
        finderBtn.className = "btn btn-secondary btn-sm";
        finderBtn.textContent = "Finder";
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

  // MARK: - Before / After Compare Modal

  function setComparePosition(pct) {
    const clamped = Math.max(0, Math.min(100, pct));
    compareBeforeImg.style.clipPath = `inset(0 ${100 - clamped}% 0 0)`;
    compareDivider.style.left = `${clamped}%`;
    compareRange.value = String(Math.round(clamped));
  }

  function openCompareModal(job) {
    compareJobId = job.id;
    compareZoomed = false;
    compareCanvas.classList.remove("zoomed");
    compareZoomBtn.textContent = "1×";

    const tok = encodeURIComponent(CFG.token);
    const idEnc = encodeURIComponent(job.id);
    compareBeforeImg.src = `${CFG.baseUrl}/api/jobs/${idEnc}/original?token=${tok}`;
    compareAfterImg.src = `${CFG.baseUrl}/api/jobs/${idEnc}/preview?token=${tok}`;

    compareTitle.textContent = job.outputFileName || job.fileName;
    if (job.originalDimensions && job.outputDimensions) {
      compareSub.textContent = `${job.originalDimensions} → ${job.outputDimensions} · ${job.changeBadge || ""}`;
      compareLabelBefore.textContent = `До · ${job.originalDimensions}`;
      compareLabelAfter.textContent = `После · ${job.outputDimensions}`;
    } else {
      compareSub.textContent = `${job.originalSizeText || ""} → ${job.compressedSizeText || ""}`;
      compareLabelBefore.textContent = "До";
      compareLabelAfter.textContent = "После";
    }

    setComparePosition(50);
    compareModal.classList.remove("hidden");
  }

  function closeCompareModal() {
    compareModal.classList.add("hidden");
    compareJobId = null;
  }

  compareCloseBtn.addEventListener("click", closeCompareModal);
  compareZoomBtn.addEventListener("click", () => {
    compareZoomed = !compareZoomed;
    compareCanvas.classList.toggle("zoomed", compareZoomed);
    compareZoomBtn.textContent = compareZoomed ? "2×" : "1×";
  });
  compareRange.addEventListener("input", () => setComparePosition(Number(compareRange.value)));

  let isDraggingCompare = false;
  function updateCompareFromPointer(clientX) {
    const rect = compareCanvas.getBoundingClientRect();
    if (rect.width <= 0) return;
    const pct = ((clientX - rect.left) / rect.width) * 100;
    setComparePosition(pct);
  }
  compareCanvas.addEventListener("pointerdown", (ev) => {
    isDraggingCompare = true;
    compareCanvas.setPointerCapture(ev.pointerId);
    updateCompareFromPointer(ev.clientX);
  });
  compareCanvas.addEventListener("pointermove", (ev) => {
    if (!isDraggingCompare) return;
    updateCompareFromPointer(ev.clientX);
  });
  compareCanvas.addEventListener("pointerup", () => {
    isDraggingCompare = false;
  });
  compareCanvas.addEventListener("pointercancel", () => {
    isDraggingCompare = false;
  });

  compareCopyBtn.addEventListener("click", async () => {
    if (!compareJobId) return;
    await copyJobFile(compareJobId);
    compareCopyBtn.textContent = "✓ Скопировано";
    setTimeout(() => { compareCopyBtn.textContent = "Копировать ⌘V"; }, 1800);
  });
  compareFinderBtn.addEventListener("click", () => {
    if (compareJobId) revealJobFile(compareJobId);
  });

  // MARK: - Event Listeners

  modeBtns.forEach((btn) => {
    btn.addEventListener("click", () => setMode(btn.dataset.mode));
  });

  photoSegBtns.forEach((btn) => {
    btn.addEventListener("click", () => setImagePreset(btn.dataset.imagePreset));
  });

  photoModelBtns.forEach((btn) => {
    btn.addEventListener("click", () => setImageModel(btn.dataset.model));
  });

  pasteImageBtn.addEventListener("click", () => pasteImageFromClipboard());

  imageUrlForm.addEventListener("submit", (ev) => {
    ev.preventDefault();
    if (imageUrlInput.value.trim()) {
      triggerImageUrlProcess(imageUrlInput.value);
    }
  });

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

  timeStartInput.addEventListener("input", () => updateTimecodeControls(true));
  timeEndInput.addEventListener("input", () => updateTimecodeControls(true));
  timeClearBtn.addEventListener("click", () => clearTimeline(true));

  // Smart one-tap chips synced with the live <video> player on the open tab
  smartFromNowBtn.addEventListener("click", () => {
    if (!liveVideoState) return;
    const nowSec = Math.floor(liveVideoState.currentTime || 0);
    timeStartInput.value = formatClockSeconds(nowSec);
    const curEnd = parseSingleSmartTimecode(timeEndInput.value);
    if (curEnd != null && !Number.isNaN(curEnd) && curEnd <= nowSec) {
      timeEndInput.value = "";
    }
    updateTimecodeControls(true);
  });

  smartPlus30Btn.addEventListener("click", () => {
    const dur = liveVideoState?.duration && isFinite(liveVideoState.duration) ? liveVideoState.duration : null;
    const nowSec = Math.floor(liveVideoState?.currentTime || 0);
    const existingStart = parseSingleSmartTimecode(timeStartInput.value);
    const existingEnd = parseSingleSmartTimecode(timeEndInput.value);

    let startSec;
    let endSec;
    if (existingStart != null && !Number.isNaN(existingStart)) {
      startSec = existingStart;
      endSec = (existingEnd != null && !Number.isNaN(existingEnd) && existingEnd > startSec)
        ? existingEnd + 30
        : startSec + 30;
    } else {
      startSec = nowSec;
      endSec = nowSec + 30;
    }
    if (dur != null) endSec = Math.min(Math.floor(dur), endSec);
    if (endSec <= startSec) endSec = startSec + 10;

    timeStartInput.value = formatClockSeconds(startSec);
    timeEndInput.value = formatClockSeconds(endSec);
    updateTimecodeControls(true);
  });

  smartToNowBtn.addEventListener("click", () => {
    if (!liveVideoState) return;
    const nowSec = Math.max(1, Math.floor(liveVideoState.currentTime || 0));
    timeEndInput.value = formatClockSeconds(nowSec);
    const curStart = parseSingleSmartTimecode(timeStartInput.value);
    if (curStart != null && !Number.isNaN(curStart) && curStart >= nowSec) {
      timeStartInput.value = "00:00";
    }
    updateTimecodeControls(true);
  });

  // Normalize casually typed timecodes (e.g. "1.15" -> "01:15", "1м 30с" -> "01:30") on blur so user sees exact parsed time!
  [timeStartInput, timeEndInput].forEach((inputEl) => {
    inputEl.addEventListener("blur", () => {
      const raw = inputEl.value.trim();
      if (!raw) return;
      if (inputEl === timeEndInput && raw.startsWith("+")) {
        const tl = evaluateTimelineState();
        if (tl.valid && tl.endStr) {
          timeStartInput.value = tl.startStr || "00:00";
          timeEndInput.value = tl.endStr;
          updateTimecodeControls(true);
        }
        return;
      }
      const parsed = parseSingleSmartTimecode(raw);
      if (parsed != null && !Number.isNaN(parsed)) {
        inputEl.value = formatClockSeconds(parsed);
        updateTimecodeControls(true);
      }
    });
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
    // Delegate to SlimVidBridge's native macOS NSOpenPanel instead so files process immediately from disk!
    if (!isTabMode && bridgeConnected) {
      const payload = activeMode === "image"
        ? { mode: "image", preset: selectedImagePreset, model: selectedImageModel }
        : { mode: "video", preset: selectedPreset };
      apiFetch("/api/pick-files", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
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

  // Direct ⌘V image paste anywhere in Popup / Tab
  window.addEventListener("paste", (ev) => {
    const tag = document.activeElement?.tagName;
    if (tag === "INPUT" || tag === "TEXTAREA") return;
    const items = Array.from(ev.clipboardData?.items || []);
    const imgItem = items.find((it) => it.type && it.type.startsWith("image/"));
    if (!imgItem) return;
    const file = imgItem.getAsFile();
    if (!file) return;
    ev.preventDefault();
    setMode("image");
    const ext = file.type.includes("jpeg") ? "jpg" : file.type.includes("webp") ? "webp" : "png";
    const namedFile = new File([file], file.name || `clipboard_${Date.now()}.${ext}`, { type: file.type });
    uploadAndProcessImage(namedFile, selectedImagePreset, selectedImageModel);
  });

  // Keyboard shortcuts inside Popup / Tab
  window.addEventListener("keydown", (ev) => {
    if (ev.key === "Escape" && !compareModal.classList.contains("hidden")) {
      ev.preventDefault();
      closeCompareModal();
      return;
    }
    if (!(ev.metaKey || ev.ctrlKey)) return;
    if (activeMode === "image") {
      if (ev.key === "1") { ev.preventDefault(); setImagePreset("upscale2x"); return; }
      if (ev.key === "2") { ev.preventDefault(); setImagePreset("upscale4x"); return; }
      if (ev.key === "3") { ev.preventDefault(); setImagePreset("removeBackground"); return; }
      if (ev.key === "4") { ev.preventDefault(); setImagePreset("compressImage"); return; }
    } else {
      if (ev.key === "1") { ev.preventDefault(); setPreset("balanced"); return; }
      if (ev.key === "2") { ev.preventDefault(); setPreset("maxQuality"); return; }
      if (ev.key === "3") { ev.preventDefault(); setPreset("webLightweight"); return; }
      if (ev.key === "4") { ev.preventDefault(); setPreset("audioMP3"); return; }
      if (ev.key === "5") { ev.preventDefault(); setPreset("audioM4A"); return; }
    }
    if (ev.key.toLowerCase() === "o") {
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
  liveVideoPollTimer = setInterval(refreshActiveVideoState, 1000);
  window.addEventListener("unload", () => clearInterval(liveVideoPollTimer));
})();
