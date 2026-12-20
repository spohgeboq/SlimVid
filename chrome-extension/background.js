async function configureSidePanel() {
  if (chrome.sidePanel && chrome.sidePanel.setPanelBehavior) {
    try {
      await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
    } catch (err) {
      console.warn("SlimVid: sidePanel behavior error:", err);
    }
  }
}

chrome.runtime.onInstalled.addListener(() => {
  configureSidePanel();
});

chrome.runtime.onStartup.addListener(() => {
  configureSidePanel();
});

configureSidePanel();

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg && msg.type === "NOTIFY_BATCH_DONE") {
    chrome.notifications.create({
      type: "basic",
      iconUrl: chrome.runtime.getURL("icons/icon128.png"),
      title: msg.title || "Сжатие завершено",
      message: msg.message || "",
      priority: 1
    });
    sendResponse({ ok: true });
    return true;
  }

  if (msg && msg.type === "OPEN_FULL_TAB") {
    chrome.tabs.create({ url: chrome.runtime.getURL("panel.html?mode=tab") });
    sendResponse({ ok: true });
    return true;
  }
  return false;
});
