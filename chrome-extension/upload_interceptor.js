(() => {
  "use strict";

  if (location.protocol !== "http:" && location.protocol !== "https:") return;

  const SUPPORTED_EXTS = new Set(["mov", "mp4", "m4v", "mkv", "webm"]);
  const MIN_SIZE_BYTES = 512 * 1024;
  const CHUNK_BYTES = 1536 * 1024;

  let settings = {
    autoCompressUploads: true,
    selectedPreset: "balanced",
    excludedHosts: []
  };

  function loadSettings() {
    if (!chrome.storage || !chrome.storage.local) return;
    chrome.storage.local.get(
      ["autoCompressUploads", "selectedPreset", "excludedHosts"],
      (res) => {
        if (!res) return;
        if (typeof res.autoCompressUploads === "boolean") {
          settings.autoCompressUploads = res.autoCompressUploads;
        }
        if (typeof res.selectedPreset === "string") {
          settings.selectedPreset = res.selectedPreset;
        }
        if (Array.isArray(res.excludedHosts)) {
          settings.excludedHosts = res.excludedHosts;
        }
      }
    );
  }

  loadSettings();

  if (chrome.storage && chrome.storage.onChanged) {
    chrome.storage.onChanged.addListener((changes, area) => {
      if (area !== "local") return;
      if (changes.autoCompressUploads) {
        settings.autoCompressUploads = Boolean(changes.autoCompressUploads.newValue);
      }
      if (changes.selectedPreset) {
        settings.selectedPreset = changes.selectedPreset.newValue || "balanced";
      }
      if (changes.excludedHosts) {
        settings.excludedHosts = Array.isArray(changes.excludedHosts.newValue)
          ? changes.excludedHosts.newValue
          : [];
      }
    });
  }

  function isInterceptionActiveHere() {
    if (!settings.autoCompressUploads) return false;
    const host = location.hostname;
    if (host && settings.excludedHosts.includes(host)) return false;
    return true;
  }

  function shouldCompressFile(file) {
    if (!file || typeof file.name !== "string") return false;
    if (file.size < MIN_SIZE_BYTES) return false;
    if (/_compressed(_\d+)?\.mp4$/i.test(file.name)) return false;
    const ext = (file.name.split(".").pop() || "").toLowerCase();
    return SUPPORTED_EXTS.has(ext);
  }

  // MARK: - Physical-Key Hotkeys (Works on Russian, English, Kazakh, and ANY macOS layout!)

  function isTypingTarget(el) {
    if (!el || !(el instanceof Element)) return false;
    const tag = el.tagName;
    if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return true;
    if (el.isContentEditable) return true;
    return false;
  }

  window.addEventListener(
    "keydown",
    (ev) => {
      if (!ev.altKey || !ev.shiftKey || ev.metaKey || ev.ctrlKey) return;
      if (ev.repeat) return;
      if (isTypingTarget(ev.target)) return;

      let command = null;
      if (ev.code === "KeyS") command = "download-current-tab";
      else if (ev.code === "KeyC") command = "download-and-compress-tab";
      else if (ev.code === "KeyA") command = "toggle-auto-compress";

      if (!command) return;
      ev.preventDefault();
      ev.stopPropagation();
      chrome.runtime.sendMessage({ type: "HOTKEY_COMMAND", command }).catch(() => {});
    },
    true
  );

  // MARK: - Shadow DOM Isolated macOS Floating Toast & Live Download Card

  let shadowRoot = null;
  let toastContainer = null;
  let noticeTimer = null;
  let liveDownloadCard = null;
  let liveDownloadHideTimer = null;

  function ensureToastHost() {
    if (shadowRoot && toastContainer && document.documentElement.contains(shadowRoot.host)) {
      return shadowRoot;
    }

    const host = document.createElement("div");
    host.id = "slimvid-floating-host";
    host.style.cssText =
      "position:fixed;right:18px;bottom:18px;z-index:2147483647;pointer-events:none;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text',sans-serif;";
    shadowRoot = host.attachShadow({ mode: "closed" });

    const style = document.createElement("style");
    style.textContent = `
      :host { all: initial; }
      .stack {
        display: flex;
        flex-direction: column;
        gap: 8px;
        align-items: flex-end;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif;
      }
      .toast {
        pointer-events: auto;
        width: 344px;
        max-width: calc(100vw - 32px);
        background: rgba(255, 255, 255, 0.96);
        color: #1d1d1f;
        border: 1px solid rgba(0, 0, 0, 0.12);
        border-radius: 14px;
        box-shadow: 0 12px 34px rgba(0, 0, 0, 0.18), 0 2px 6px rgba(0, 0, 0, 0.08);
        backdrop-filter: blur(16px);
        -webkit-backdrop-filter: blur(16px);
        padding: 11px 13px;
        display: flex;
        flex-direction: column;
        gap: 8px;
        font-size: 12.5px;
        line-height: 1.38;
        animation: svIn 0.18s ease-out;
      }
      @media (prefers-color-scheme: dark) {
        .toast {
          background: rgba(34, 34, 38, 0.95);
          color: #f5f5f7;
          border-color: rgba(255, 255, 255, 0.14);
          box-shadow: 0 14px 38px rgba(0, 0, 0, 0.48);
        }
        .sub { color: #a1a1a6; }
        .track { background: rgba(255, 255, 255, 0.1); }
        .btn {
          background: rgba(255, 255, 255, 0.08);
          color: #f5f5f7;
          border-color: rgba(255, 255, 255, 0.16);
        }
        .btn:hover { background: rgba(255, 255, 255, 0.15); }
        .close-x { color: #a1a1a6; }
        .close-x:hover { color: #f5f5f7; }
      }
      @keyframes svIn {
        from { opacity: 0; transform: translateY(8px) scale(0.98); }
        to { opacity: 1; transform: translateY(0) scale(1); }
      }
      .top {
        display: flex;
        align-items: center;
        gap: 9px;
      }
      .icon {
        width: 28px;
        height: 28px;
        border-radius: 7px;
        flex-shrink: 0;
        display: block;
      }
      .meta {
        flex: 1;
        min-width: 0;
      }
      .title {
        font-weight: 600;
        white-space: nowrap;
        overflow: hidden;
        text-overflow: ellipsis;
      }
      .sub {
        font-size: 11px;
        color: #6e6e73;
        font-variant-numeric: tabular-nums;
      }
      .close-x {
        border: none;
        background: transparent;
        color: #8e8e93;
        font-size: 16px;
        line-height: 1;
        cursor: pointer;
        padding: 2px 4px;
        border-radius: 5px;
      }
      .close-x:hover { color: #1d1d1f; }
      .track {
        width: 100%;
        height: 5px;
        border-radius: 999px;
        background: rgba(0, 0, 0, 0.08);
        overflow: hidden;
      }
      .fill {
        height: 100%;
        border-radius: 999px;
        background: #0a84ff;
        transition: width 0.2s ease-out;
      }
      .fill.indet {
        width: 35% !important;
        animation: svSlide 1.2s ease-in-out infinite;
      }
      @keyframes svSlide {
        0% { transform: translateX(-100%); }
        100% { transform: translateX(300%); }
      }
      .actions {
        display: flex;
        align-items: center;
        justify-content: flex-end;
        gap: 6px;
        flex-wrap: wrap;
      }
      .btn {
        border: 1px solid rgba(0, 0, 0, 0.14);
        background: #fff;
        color: #1d1d1f;
        border-radius: 7px;
        padding: 4px 9px;
        font-size: 11.5px;
        font-weight: 550;
        cursor: pointer;
        font-family: inherit;
      }
      .btn:hover { background: #f2f2f7; }
      .btn-accent {
        background: #0a84ff;
        color: #fff;
        border-color: transparent;
      }
      .btn-accent:hover { background: #0070e0; }
      .btn-copied {
        color: #248a3d !important;
        border-color: #248a3d !important;
      }
      .toast.success .title { color: #248a3d; }
      .toast.error .title { color: #d70015; }
      .toast.warn .title { color: #c96a00; }
      @media (prefers-color-scheme: dark) {
        .toast.success .title { color: #32d74b; }
        .toast.error .title { color: #ff453a; }
        .toast.warn .title { color: #ff9f0a; }
        .btn-copied { color: #32d74b !important; border-color: #32d74b !important; }
      }
    `;
    shadowRoot.appendChild(style);

    toastContainer = document.createElement("div");
    toastContainer.className = "stack";
    shadowRoot.appendChild(toastContainer);

    (document.documentElement || document.body).appendChild(host);
    return shadowRoot;
  }

  function showNoticeToast(text, kind = "info", durationMs = 3200) {
    ensureToastHost();
    const existing = toastContainer.querySelector(".sv-notice");
    if (existing) existing.remove();
    clearTimeout(noticeTimer);

    const card = document.createElement("div");
    card.className = `toast sv-notice ${kind}`;
    const top = document.createElement("div");
    top.className = "top";

    const img = document.createElement("img");
    img.className = "icon";
    img.src = chrome.runtime.getURL("icons/icon48.png");
    img.alt = "SlimVid";
    top.appendChild(img);

    const meta = document.createElement("div");
    meta.className = "meta";
    const title = document.createElement("div");
    title.className = "title";
    title.textContent = "SlimVid";
    const sub = document.createElement("div");
    sub.className = "sub";
    sub.style.whiteSpace = "normal";
    sub.textContent = text;
    meta.appendChild(title);
    meta.appendChild(sub);
    top.appendChild(meta);

    card.appendChild(top);
    toastContainer.appendChild(card);

    noticeTimer = setTimeout(() => card.remove(), durationMs);
  }

  function renderLiveDownloadCard(job) {
    ensureToastHost();
    clearTimeout(liveDownloadHideTimer);

    if (!liveDownloadCard || !toastContainer.contains(liveDownloadCard)) {
      liveDownloadCard = document.createElement("div");
      toastContainer.appendChild(liveDownloadCard);
    }

    const status = job.status;
    let kindClass = "";
    if (status === "completed" || status === "downloaded") kindClass = "success";
    else if (status === "failed") kindClass = "error";

    liveDownloadCard.className = `toast ${kindClass}`;
    liveDownloadCard.innerHTML = "";

    const top = document.createElement("div");
    top.className = "top";

    const img = document.createElement("img");
    img.className = "icon";
    img.src = chrome.runtime.getURL("icons/icon48.png");
    img.alt = "SlimVid";
    top.appendChild(img);

    const meta = document.createElement("div");
    meta.className = "meta";
    const title = document.createElement("div");
    title.className = "title";
    const sub = document.createElement("div");
    sub.className = "sub";

    const isImage = job.mediaType === "image";

    if (status === "downloading" || status === "queued") {
      title.textContent = job.fileName || (isImage ? "Загрузка фото…" : "Скачивание видео…");
      const pct = Math.round((job.fraction || 0) * 100);
      if (job.statusDetail) {
        sub.textContent = job.statusDetail;
      } else if (pct > 0) {
        const parts = [`Скачивание ${pct}%`];
        if (job.downloadSpeedText) parts.push(job.downloadSpeedText);
        if (job.etaText) parts.push(`ETA ${job.etaText}`);
        sub.textContent = parts.join(" · ");
      } else {
        sub.textContent = isImage ? "Загрузка изображения…" : "Поиск видеопотока…";
      }
    } else if (status === "processing") {
      title.textContent = job.fileName || "Обработка фото…";
      const pct = Math.round((job.fraction || 0) * 100);
      sub.textContent = job.statusDetail || `Обработка… ${pct}%`;
    } else if (status === "probing") {
      title.textContent = job.fileName || "Видео";
      sub.textContent = "Чтение метаданных (ffprobe)…";
    } else if (status === "compressing") {
      const isAudio = job.preset === "audioMP3" || job.preset === "audioM4A";
      const outExt = job.preset === "audioMP3" ? "MP3" : job.preset === "audioM4A" ? "M4A" : "MP4";
      title.textContent = isAudio
        ? `Извлекаю ${outExt}: «${job.fileName || "видео"}»`
        : `Сжимаю «${job.fileName || "видео"}»`;
      const pct = Math.round((job.fraction || 0) * 100);
      if (job.isFinalizing) {
        sub.textContent = `99% · Финализация ${outExt}…`;
      } else {
        const parts = [`${pct}%`];
        if (job.etaText) parts.push(`осталось ${job.etaText}`);
        if (job.speed && job.speed > 0.05) parts.push(`${job.speed.toFixed(1)}×`);
        sub.textContent = parts.join(" · ");
      }
    } else if (status === "downloaded") {
      const isAudio = job.preset === "audioMP3" || job.preset === "audioM4A";
      title.textContent = isAudio
        ? `✓ Звук готов: ${job.outputFileName || job.fileName}`
        : `✓ Сохранено: ${job.outputFileName || job.fileName}`;
      sub.textContent = `~/Downloads · ${job.originalSizeText || ""}${job.metadataSummary ? " · " + job.metadataSummary : ""}`;
    } else if (status === "completed") {
      title.textContent = `✓ Готово: ${job.outputFileName || job.fileName}`;
      if (isImage) {
        if (job.preset === "upscale2x" || job.preset === "upscale4x") {
          sub.textContent = `${job.originalDimensions || ""} → ${job.outputDimensions || ""} (${job.changeBadge || ""}) · ${job.compressedSizeText || ""}`;
        } else if (job.preset === "removeBackground") {
          sub.textContent = `Фон удалён · ${job.outputDimensions || ""} · PNG`;
        } else {
          sub.textContent = `${job.originalSizeText || ""} → ${job.compressedSizeText || ""} (${job.changeBadge || ""})`;
        }
      } else {
        sub.textContent = `${job.originalSizeText || ""} → ${job.compressedSizeText || ""} (${job.changeBadge || ""})`;
      }
    } else if (status === "failed") {
      title.textContent = isImage ? "SlimVid — не удалось обработать фото" : "SlimVid — не удалось скачать";
      sub.style.whiteSpace = "normal";
      sub.textContent = job.errorMessage || "Неизвестная ошибка";
    } else if (status === "cancelled") {
      title.textContent = "Отменено";
      sub.textContent = job.fileName || "";
    }

    meta.appendChild(title);
    meta.appendChild(sub);
    top.appendChild(meta);

    if (status === "downloaded" || status === "completed" || status === "failed" || status === "cancelled") {
      const closeBtn = document.createElement("button");
      closeBtn.type = "button";
      closeBtn.className = "close-x";
      closeBtn.textContent = "×";
      closeBtn.addEventListener("click", () => {
        if (liveDownloadCard) liveDownloadCard.remove();
        liveDownloadCard = null;
      });
      top.appendChild(closeBtn);
    }

    liveDownloadCard.appendChild(top);

    const isWorking = status === "queued" || status === "downloading" || status === "probing" || status === "compressing" || status === "processing";
    if (isWorking) {
      const track = document.createElement("div");
      track.className = "track";
      const fill = document.createElement("div");
      const pct = Math.round((job.fraction || 0) * 100);
      const indet = (status === "queued" || status === "probing" || (status === "downloading" && pct === 0));
      fill.className = "fill" + (indet ? " indet" : "");
      fill.style.width = `${Math.max(3, Math.min(100, pct))}%`;
      track.appendChild(fill);
      liveDownloadCard.appendChild(track);

      if (job.id && job.id !== "pending") {
        const actions = document.createElement("div");
        actions.className = "actions";
        const cancelBtn = document.createElement("button");
        cancelBtn.type = "button";
        cancelBtn.className = "btn";
        cancelBtn.textContent = "Отменить";
        cancelBtn.addEventListener("click", () => {
          chrome.runtime.sendMessage({ type: "INPAGE_JOB_ACTION", jobId: job.id, action: "cancel" }).catch(() => {});
        });
        actions.appendChild(cancelBtn);
        liveDownloadCard.appendChild(actions);
      }
    } else if (status === "downloaded" || status === "completed") {
      const actions = document.createElement("div");
      actions.className = "actions";

      if (status === "downloaded" && job.canCompress) {
        const compBtn = document.createElement("button");
        compBtn.type = "button";
        compBtn.className = "btn btn-accent";
        compBtn.textContent = "Сжать";
        compBtn.addEventListener("click", () => {
          compBtn.disabled = true;
          compBtn.textContent = "Запуск…";
          chrome.runtime.sendMessage({ type: "INPAGE_JOB_ACTION", jobId: job.id, action: "compress" }).catch(() => {});
        });
        actions.appendChild(compBtn);
      }

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "btn" + (job.autoCopied ? " btn-copied" : "");
      copyBtn.textContent = job.autoCopied ? "✓ В буфере ⌘V" : "Копировать ⌘V";
      copyBtn.addEventListener("click", () => {
        chrome.runtime.sendMessage({ type: "INPAGE_JOB_ACTION", jobId: job.id, action: "copy" }, (r) => {
          if (r && r.ok) {
            copyBtn.textContent = "✓ Скопировано";
            copyBtn.classList.add("btn-copied");
          }
        });
      });
      actions.appendChild(copyBtn);

      const finderBtn = document.createElement("button");
      finderBtn.type = "button";
      finderBtn.className = "btn";
      finderBtn.textContent = "В Finder";
      finderBtn.addEventListener("click", () => {
        chrome.runtime.sendMessage({ type: "INPAGE_JOB_ACTION", jobId: job.id, action: "reveal" }).catch(() => {});
      });
      actions.appendChild(finderBtn);

      liveDownloadCard.appendChild(actions);
      liveDownloadHideTimer = setTimeout(() => {
        if (liveDownloadCard) liveDownloadCard.remove();
        liveDownloadCard = null;
      }, 12000);
    } else {
      liveDownloadHideTimer = setTimeout(() => {
        if (liveDownloadCard) liveDownloadCard.remove();
        liveDownloadCard = null;
      }, 6500);
    }
  }

  function createProgressToast(fileName, onUseOriginal, onCancel) {
    ensureToastHost();
    const card = document.createElement("div");
    card.className = "toast";

    const top = document.createElement("div");
    top.className = "top";

    const img = document.createElement("img");
    img.className = "icon";
    img.src = chrome.runtime.getURL("icons/icon48.png");
    img.alt = "SlimVid";
    top.appendChild(img);

    const meta = document.createElement("div");
    meta.className = "meta";

    const title = document.createElement("div");
    title.className = "title";
    title.textContent = `Сжимаю «${fileName}»`;

    const sub = document.createElement("div");
    sub.className = "sub";
    sub.textContent = "Подготовка…";

    meta.appendChild(title);
    meta.appendChild(sub);
    top.appendChild(meta);
    card.appendChild(top);

    const track = document.createElement("div");
    track.className = "track";
    const fill = document.createElement("div");
    fill.className = "fill";
    fill.style.width = "4%";
    track.appendChild(fill);
    card.appendChild(track);

    const actions = document.createElement("div");
    actions.className = "actions";

    const origBtn = document.createElement("button");
    origBtn.type = "button";
    origBtn.className = "btn";
    origBtn.textContent = "Оригинал";
    origBtn.title = "Пропустить сжатие и сразу отправить исходный файл";
    origBtn.addEventListener("click", onUseOriginal);

    const cancelBtn = document.createElement("button");
    cancelBtn.type = "button";
    cancelBtn.className = "btn";
    cancelBtn.textContent = "Отмена";
    cancelBtn.addEventListener("click", onCancel);

    actions.appendChild(origBtn);
    actions.appendChild(cancelBtn);
    card.appendChild(actions);

    toastContainer.appendChild(card);

    return {
      update(percent, text) {
        fill.style.width = `${Math.max(3, Math.min(100, percent))}%`;
        sub.textContent = text;
      },
      remove() {
        card.remove();
      }
    };
  }

  // Listen for toasts, live download updates, and <video> scan requests from background.js
  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (!msg || !msg.type) return false;

    if (msg.type === "SLIMVID_TOAST") {
      showNoticeToast(msg.text || "", msg.kind || "info", msg.durationMs || 3200);
      return false;
    }

    if (msg.type === "SLIMVID_DOWNLOAD_UPDATE" && msg.job) {
      renderLiveDownloadCard(msg.job);
      return false;
    }

    if (msg.type === "SLIMVID_GET_VIDEO_STATE") {
      const videos = Array.from(document.querySelectorAll("video")).filter(
        (v) => (isFinite(v.duration) && v.duration > 0) || v.currentTime > 0
      );
      if (videos.length === 0) {
        sendResponse({ ok: false });
        return true;
      }
      videos.sort((a, b) => {
        const aPlaying = !a.paused && !a.ended ? 1 : 0;
        const bPlaying = !b.paused && !b.ended ? 1 : 0;
        if (aPlaying !== bPlaying) return bPlaying - aPlaying;
        return ((b.clientWidth || 0) * (b.clientHeight || 0)) - ((a.clientWidth || 0) * (a.clientHeight || 0));
      });
      const v = videos[0];
      sendResponse({
        ok: true,
        currentTime: isFinite(v.currentTime) ? Math.max(0, v.currentTime) : 0,
        duration: isFinite(v.duration) && v.duration > 0 ? v.duration : null,
        paused: Boolean(v.paused)
      });
      return true;
    }

    if (msg.type === "SLIMVID_GRAB_IMAGE" && msg.url) {
      (async () => {
        try {
          const resp = await fetch(msg.url, { credentials: "include" });
          if (resp.ok) {
            const blob = await resp.blob();
            if (blob && blob.size > 0 && !blob.type.includes("text/html")) {
              const buf = await blob.arrayBuffer();
              const mime = blob.type || "image/png";
              const ext = mime.includes("jpeg") || mime.includes("jpg")
                ? "jpg"
                : mime.includes("webp")
                  ? "webp"
                  : "png";
              let stem = "image";
              try {
                const u = new URL(msg.url);
                const last = (u.pathname.split("/").pop() || "").replace(/\.[^.]+$/, "");
                if (last && last.length >= 2) stem = last.slice(0, 64);
              } catch (_e) {}
              sendResponse({
                ok: true,
                base64: arrayBufferToBase64(buf),
                mimeType: mime,
                fileName: `${stem}.${ext}`
              });
              return;
            }
          }
        } catch (_e) {}

        // Canvas fallback for same-origin or already-decoded <img> elements
        try {
          const imgs = Array.from(document.querySelectorAll("img"));
          const match = imgs.find((el) => el.currentSrc === msg.url || el.src === msg.url);
          if (match && match.naturalWidth > 0 && match.naturalHeight > 0) {
            const canvas = document.createElement("canvas");
            canvas.width = match.naturalWidth;
            canvas.height = match.naturalHeight;
            const ctx = canvas.getContext("2d");
            ctx.drawImage(match, 0, 0);
            const dataUrl = canvas.toDataURL("image/png");
            const b64 = dataUrl.split(",")[1];
            if (b64) {
              sendResponse({ ok: true, base64: b64, mimeType: "image/png", fileName: "image.png" });
              return;
            }
          }
        } catch (_e) {}

        sendResponse({ ok: false });
      })();
      return true;
    }

    if (msg.type === "SLIMVID_SCAN_VIDEOS") {
      const urls = [];
      const add = (u) => {
        if (typeof u === "string" && (u.startsWith("http://") || u.startsWith("https://")) && !urls.includes(u)) {
          urls.push(u);
        }
      };
      const videos = Array.from(document.querySelectorAll("video"));
      videos.sort((a, b) => {
        const aPlaying = !a.paused && !a.ended ? 1 : 0;
        const bPlaying = !b.paused && !b.ended ? 1 : 0;
        if (aPlaying !== bPlaying) return bPlaying - aPlaying;
        return ((b.clientWidth || 0) * (b.clientHeight || 0)) - ((a.clientWidth || 0) * (a.clientHeight || 0));
      });
      for (const v of videos) {
        add(v.currentSrc);
        add(v.src);
        for (const s of v.querySelectorAll("source")) add(s.src);
      }
      sendResponse({ urls });
      return true;
    }

    return false;
  });

  // MARK: - Chunked Compression via background.js Port (100% CSP-proof)

  function arrayBufferToBase64(buffer) {
    const bytes = new Uint8Array(buffer);
    let binary = "";
    const step = 0x8000;
    for (let i = 0; i < bytes.length; i += step) {
      binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
    }
    return btoa(binary);
  }

  function base64ToUint8Array(b64) {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) {
      bytes[i] = bin.charCodeAt(i);
    }
    return bytes;
  }

  function compressFileViaBridge(file, preset) {
    return new Promise((resolve) => {
      let settled = false;
      let port = null;
      let userAction = null;
      let resultChunks = [];

      const finish = (outcome) => {
        if (settled) return;
        settled = true;
        toast.remove();
        try {
          if (port) port.disconnect();
        } catch (_e) {}
        resolve(outcome);
      };

      const toast = createProgressToast(
        file.name,
        () => {
          userAction = "original";
          try {
            if (port) port.postMessage({ type: "CANCEL" });
          } catch (_e) {}
          finish({ status: "original", file });
        },
        () => {
          userAction = "cancel";
          try {
            if (port) port.postMessage({ type: "CANCEL" });
          } catch (_e) {}
          finish({ status: "cancelled" });
        }
      );

      try {
        port = chrome.runtime.connect({ name: "slimvid-intercept" });
      } catch (_err) {
        finish({ status: "fallback", file, error: "Расширение перезагружено" });
        return;
      }

      let uploadOffset = 0;

      async function sendNextChunk() {
        if (settled || userAction) return;
        if (uploadOffset >= file.size) {
          toast.update(12, "Запуск FFmpeg…");
          port.postMessage({ type: "FINISH" });
          return;
        }
        const slice = file.slice(uploadOffset, uploadOffset + CHUNK_BYTES);
        const buf = await slice.arrayBuffer();
        if (settled || userAction) return;
        uploadOffset += buf.byteLength;
        const upPct = Math.round((uploadOffset / file.size) * 10);
        toast.update(Math.max(3, upPct), `Передача в локальный FFmpeg… ${Math.round((uploadOffset / file.size) * 100)}%`);
        port.postMessage({ type: "CHUNK", data: arrayBufferToBase64(buf) });
      }

      port.onMessage.addListener((msg) => {
        if (settled || !msg) return;

        if (msg.type === "READY") {
          sendNextChunk();
        } else if (msg.type === "CHUNK_ACK") {
          sendNextChunk();
        } else if (msg.type === "PROGRESS" && msg.job) {
          const j = msg.job;
          if (j.status === "probing") {
            toast.update(14, "Анализ видео (ffprobe)…");
          } else if (j.status === "compressing") {
            const frac = j.fraction || 0;
            const barPct = 15 + Math.round(frac * 80);
            const realPct = Math.round(frac * 100);
            if (j.isFinalizing) {
              toast.update(95, "99% · Финализация MP4…");
            } else {
              const parts = [`${realPct}%`];
              if (j.etaText) parts.push(`осталось ${j.etaText}`);
              if (j.speed && j.speed > 0.05) parts.push(`${j.speed.toFixed(1)}×`);
              toast.update(barPct, parts.join(" · "));
            }
          }
        } else if (msg.type === "RESULT_CHUNK") {
          resultChunks.push(base64ToUint8Array(msg.data));
          const got = resultChunks.reduce((s, c) => s + c.byteLength, 0);
          const total = msg.totalSize || got || 1;
          const pct = 95 + Math.round((got / total) * 5);
          toast.update(pct, "Передача сжатого MP4 на сайт…");
        } else if (msg.type === "DONE") {
          const outName = msg.outputFileName || `${file.name.replace(/\.[^.]+$/, "")}_compressed.mp4`;
          const compressedFile = new File(resultChunks, outName, {
            type: "video/mp4",
            lastModified: Date.now()
          });
          finish({ status: "compressed", file: compressedFile, job: msg.job });
        } else if (msg.type === "CANCELLED") {
          finish({ status: userAction === "original" ? "original" : "cancelled", file });
        } else if (msg.type === "ERROR") {
          finish({ status: "fallback", file, error: msg.error || "Ошибка сжатия" });
        }
      });

      port.onDisconnect.addListener(() => {
        if (!settled) {
          finish({ status: "fallback", file, error: "Соединение с SlimVidBridge прервано" });
        }
      });

      port.postMessage({
        type: "START",
        fileName: file.name,
        preset,
        totalSize: file.size
      });
    });
  }

  async function processFileList(files) {
    const outFiles = [];
    let compressedCount = 0;
    let totalOrig = 0;
    let totalComp = 0;

    for (const file of files) {
      if (!shouldCompressFile(file)) {
        outFiles.push(file);
        continue;
      }

      const outcome = await compressFileViaBridge(file, settings.selectedPreset);
      if (outcome.status === "cancelled") {
        return { cancelled: true, files: [] };
      }
      if (outcome.status === "compressed") {
        outFiles.push(outcome.file);
        compressedCount += 1;
        totalOrig += file.size;
        totalComp += outcome.file.size;
      } else if (outcome.status === "original") {
        outFiles.push(file);
      } else {
        outFiles.push(file);
        if (outcome.error) {
          showNoticeToast(`Отправлен оригинал (${outcome.error})`, "warn", 3200);
        }
      }
    }

    if (compressedCount > 0 && totalOrig > 0) {
      const pct = Math.round(((totalOrig - totalComp) / totalOrig) * 100);
      const fromStr = formatBytes(totalOrig);
      const toStr = formatBytes(totalComp);
      const badge = pct > 0 ? `−${pct}%` : pct < 0 ? `+${Math.abs(pct)}%` : "0%";
      showNoticeToast(`Сжато и передано на сайт: ${fromStr} → ${toStr} (${badge})`, "success", 3600);
    }

    return { cancelled: false, files: outFiles };
  }

  function formatBytes(bytes) {
    if (bytes < 1000) return `${bytes} Б`;
    const units = ["КБ", "МБ", "ГБ"];
    let val = bytes / 1000;
    let idx = 0;
    while (val >= 1000 && idx < units.length - 1) {
      val /= 1000;
      idx += 1;
    }
    return `${val >= 100 ? Math.round(val) : val.toFixed(1).replace(".", ",")} ${units[idx]}`;
  }

  // MARK: - Capture-Phase Upload Interception (<input type="file"> & Drag-and-Drop)

  const bypassedEvents = new WeakSet();
  const busyInputs = new WeakSet();

  document.addEventListener(
    "change",
    (event) => {
      if (bypassedEvents.has(event)) return;
      if (!isInterceptionActiveHere()) return;

      const input = event.target;
      if (!(input instanceof HTMLInputElement) || input.type !== "file") return;
      if (busyInputs.has(input)) return;

      const files = Array.from(input.files || []);
      if (!files.some(shouldCompressFile)) return;

      event.stopImmediatePropagation();
      event.preventDefault();
      busyInputs.add(input);

      processFileList(files).then((res) => {
        busyInputs.delete(input);
        if (res.cancelled) {
          try {
            input.value = "";
          } catch (_e) {}
          return;
        }
        try {
          const dt = new DataTransfer();
          for (const f of res.files) dt.items.add(f);
          input.files = dt.files;

          const inputEv = new Event("input", { bubbles: true, composed: true });
          const changeEv = new Event("change", { bubbles: true, composed: true });
          bypassedEvents.add(inputEv);
          bypassedEvents.add(changeEv);
          input.dispatchEvent(inputEv);
          input.dispatchEvent(changeEv);
        } catch (err) {
          console.warn("SlimVid: failed re-dispatching input files:", err);
        }
      });
    },
    true
  );

  window.addEventListener(
    "drop",
    (event) => {
      if (bypassedEvents.has(event)) return;
      if (!isInterceptionActiveHere()) return;

      const files = Array.from(event.dataTransfer?.files || []);
      if (!files.some(shouldCompressFile)) return;

      const target = event.target;
      const clientX = event.clientX;
      const clientY = event.clientY;

      event.stopImmediatePropagation();
      event.preventDefault();

      processFileList(files).then((res) => {
        if (res.cancelled || !target) return;
        try {
          const dt = new DataTransfer();
          for (const f of res.files) dt.items.add(f);

          const syntheticDrop = new DragEvent("drop", {
            bubbles: true,
            cancelable: true,
            composed: true,
            dataTransfer: dt,
            clientX,
            clientY
          });
          bypassedEvents.add(syntheticDrop);
          target.dispatchEvent(syntheticDrop);
        } catch (err) {
          console.warn("SlimVid: failed re-dispatching drop event:", err);
        }
      });
    },
    true
  );
})();
