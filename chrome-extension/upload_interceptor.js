(() => {
  "use strict";

  // Never run inside extension pages or non-HTTP pages.
  if (location.protocol !== "http:" && location.protocol !== "https:") return;

  const SUPPORTED_EXTS = new Set(["mov", "mp4", "m4v", "mkv", "webm"]);
  const MIN_SIZE_BYTES = 512 * 1024; // 512 KB minimum so tiny clips pass through instantly
  const CHUNK_BYTES = 1536 * 1024; // 1.5 MB chunk size -> constant ~3 MB memory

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
    // Never double-compress files already compressed by SlimVid.
    if (/_compressed(_\d+)?\.mp4$/i.test(file.name)) return false;
    const ext = (file.name.split(".").pop() || "").toLowerCase();
    return SUPPORTED_EXTS.has(ext);
  }

  // MARK: - Shadow DOM Isolated macOS Floating Toast UI

  let shadowRoot = null;
  let toastContainer = null;
  let noticeTimer = null;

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
        width: 332px;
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
      .actions {
        display: flex;
        align-items: center;
        justify-content: flex-end;
        gap: 6px;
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
      .toast.success .title { color: #248a3d; }
      .toast.error .title { color: #d70015; }
      .toast.warn .title { color: #c96a00; }
      @media (prefers-color-scheme: dark) {
        .toast.success .title { color: #32d74b; }
        .toast.error .title { color: #ff453a; }
        .toast.warn .title { color: #ff9f0a; }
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

    noticeTimer = setTimeout(() => {
      card.remove();
    }, durationMs);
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

  // Listen for hotkey / download toasts from background.js
  chrome.runtime.onMessage.addListener((msg) => {
    if (msg && msg.type === "SLIMVID_TOAST") {
      showNoticeToast(msg.text || "", msg.kind || "info", msg.durationMs || 3200);
    }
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
      let userAction = null; // "original" | "cancel"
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
        const upPct = Math.round((uploadOffset / file.size) * 10); // 0..10% bar for upload phase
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
            const barPct = 15 + Math.round(frac * 80); // 15..95%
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
          // Graceful fail-open: pass original file so user can still send if bridge is down.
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
        // Fallback: pass original cleanly and inform briefly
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
