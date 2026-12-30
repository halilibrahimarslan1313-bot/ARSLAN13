"use strict";

const state = {
  rows: [],
  fileName: "",
  selected: null,
  start: null,
  direction: 1,
  zoom: 1,
  tableRows: 2,
  connected: false,
  apiBaseUrl: "http://192.168.4.1",
  speed: "medium",
  lastSyncCursor: "",
  statusPollTimer: null,
  activeMotion: null,
  holdTimer: null,
  holdStarted: false,
  suppressClick: false,
  holdPoint: null,
  dragDirection: 0,
};

const $ = (selector) => document.querySelector(selector);
const els = {
  upload: $("#cad-file"),
  empty: $("#empty-state"),
  workspace: $("#map-workspace"),
  rows: $("#rows"),
  canvas: $("#map-canvas"),
  tableCount: $("#table-count"),
  dialog: $("#panel-dialog"),
  toast: $("#toast"),
};

const storageKey = "cim-enerji-session-v1";

function showToast(message) {
  els.toast.textContent = message;
  els.toast.classList.add("show");
  clearTimeout(showToast.timeout);
  showToast.timeout = setTimeout(() => els.toast.classList.remove("show"), 3200);
}

function saveSession() {
  try {
    localStorage.setItem(storageKey, JSON.stringify({
      fileName: state.fileName,
      rows: state.rows.map((row) => ({ ...row, thermalPngBase64: undefined })),
      selected: state.selected,
      start: state.start,
      direction: state.direction,
      tableRows: state.tableRows,
      apiBaseUrl: $("#api-base").value.trim(),
      speed: state.speed,
      lastSyncCursor: state.lastSyncCursor,
    }));
  } catch (error) {
    showToast("Oturum bu tarayıcıda kaydedilemedi.");
  }
}

function restoreSession() {
  try {
    const saved = JSON.parse(localStorage.getItem(storageKey) || "null");
    if (!saved) return;
    state.apiBaseUrl = saved.apiBaseUrl || state.apiBaseUrl;
    state.speed = ["max", "medium", "low"].includes(saved.speed) ? saved.speed : "medium";
    state.lastSyncCursor = typeof saved.lastSyncCursor === "string" ? saved.lastSyncCursor : "";
    $("#api-base").value = state.apiBaseUrl;
    document.querySelectorAll("[data-speed]").forEach((button) => {
      button.classList.toggle("selected", button.dataset.speed === state.speed);
    });
    if (!Array.isArray(saved.rows) || saved.rows.length === 0) return;
    state.fileName = saved.fileName || "";
    state.rows = saved.rows;
    state.selected = saved.selected || null;
    state.start = saved.start || null;
    state.direction = saved.direction === -1 ? -1 : 1;
    state.tableRows = Math.min(4, Math.max(1, Number(saved.tableRows) || 2));
    els.tableCount.value = String(state.tableRows);
    renderMap();
  } catch {
    localStorage.removeItem(storageKey);
  }
}

function parseDxf(source) {
  const lines = source.replace(/\r/g, "").split("\n");
  const pairs = [];
  for (let i = 0; i + 1 < lines.length; i += 2) {
    pairs.push([lines[i].trim(), lines[i + 1].trim()]);
  }
  const entities = [];
  let insideEntities = false;
  for (let i = 0; i < pairs.length; i++) {
    const [code, value] = pairs[i];
    if (code === "2" && value === "ENTITIES") insideEntities = true;
    if (insideEntities && code === "0" && value === "ENDSEC") break;
    if (!insideEntities || code !== "0" || !["LWPOLYLINE", "INSERT"].includes(value)) continue;
    const type = value;
    const data = [];
    for (i += 1; i < pairs.length && pairs[i][0] !== "0"; i++) data.push(pairs[i]);
    i -= 1;
    if (type === "INSERT") {
      const x = Number(data.find(([c]) => c === "10")?.[1]);
      const y = Number(data.find(([c]) => c === "20")?.[1]);
      if (Number.isFinite(x) && Number.isFinite(y)) entities.push({ x, y, kind: "insert" });
      continue;
    }
    const flags = Number(data.find(([c]) => c === "70")?.[1] || 0);
    const points = [];
    for (let j = 0; j < data.length; j++) {
      if (data[j][0] !== "10") continue;
      const x = Number(data[j][1]);
      const nextY = data.slice(j + 1).find(([c]) => c === "20")?.[1];
      const y = Number(nextY);
      if (Number.isFinite(x) && Number.isFinite(y)) points.push({ x, y });
    }
    if ((flags & 1) !== 0 && isRectangular(points)) {
      const ys = points.map((point) => point.y);
      entities.push({
        x: points.reduce((sum, point) => sum + point.x, 0) / points.length,
        y: points.reduce((sum, point) => sum + point.y, 0) / points.length,
        height: Math.max(...ys) - Math.min(...ys),
        kind: "panel",
      });
    }
  }
  const panels = entities.filter((entity) => entity.kind === "panel");
  const inserts = entities.filter((entity) => entity.kind === "insert");
  const points = panels.length ? panels : inserts;
  if (!points.length) return [];
  return groupIntoRows(points);
}

function isRectangular(points) {
  if (points.length !== 4) return false;
  const xs = [...new Set(points.map((point) => point.x.toFixed(3)))];
  const ys = [...new Set(points.map((point) => point.y.toFixed(3)))];
  return xs.length === 2 && ys.length === 2;
}

function groupIntoRows(points) {
  const sorted = [...points].sort((a, b) => b.y - a.y || a.x - b.x);
  const yValues = sorted.map((point) => point.y);
  const distinct = [...yValues].sort((a, b) => b - a);
  const gaps = distinct.slice(1).map((value, index) => distinct[index] - value).filter((gap) => gap > 0);
  const medianGap = gaps.length ? [...gaps].sort((a, b) => a - b)[Math.floor(gaps.length / 2)] : 0;
  const heights = points.map((point) => point.height).filter((height) => height > 0).sort((a, b) => a - b);
  const typicalHeight = heights.length ? heights[Math.floor(heights.length / 2)] : 0;
  const tolerance = typicalHeight ? typicalHeight * 0.45 : (medianGap > 0 ? medianGap * 0.15 : 0.01);
  const groups = [];
  for (const point of sorted) {
    let group = groups.find((candidate) => Math.abs(candidate.y - point.y) <= tolerance);
    if (!group) {
      group = { y: point.y, points: [] };
      groups.push(group);
    }
    group.points.push(point);
    group.y = group.points.reduce((sum, item) => sum + item.y, 0) / group.points.length;
  }
  return groups
    .sort((a, b) => b.y - a.y)
    .map((group) => ({
      panels: group.points.sort((a, b) => a.x - b.x).length,
      scanned: [],
      y: group.y,
    }));
}

async function loadCadFile(file) {
  if (!file) return;
  const extension = file.name.split(".").pop().toLowerCase();
  if (extension === "dwg") {
    showToast("DWG dosyası algılandı; haritayı okuyabilmek için AutoCAD'de DXF olarak dışa aktar.");
    return;
  }
  if (extension !== "dxf") {
    showToast("Yalnızca AutoCAD DXF ve DWG dosyaları seçilebilir.");
    return;
  }
  try {
    const text = await file.text();
    const parsedRows = parseDxf(text);
    if (!parsedRows.length) {
      showToast("Bu DXF içinde kapalı panel dikdörtgeni veya panel INSERT nesnesi bulunamadı.");
      return;
    }
    state.fileName = file.name;
    state.rows = parsedRows;
    state.selected = null;
    state.start = null;
    state.lastSyncCursor = "";
    renderMap();
    saveSession();
  } catch (error) {
    showToast(`DXF okunamadı: ${error.message}`);
  } finally {
    els.upload.value = "";
  }
}

function tableAndRow(index) {
  return {
    table: Math.floor(index / state.tableRows) + 1,
    row: (index % state.tableRows) + 1,
  };
}

function renderMap() {
  const hasMap = state.rows.length > 0;
  els.empty.hidden = hasMap;
  els.workspace.hidden = !hasMap;
  $("#stats-grid").hidden = !hasMap;
  $("#bottom-actions").hidden = !hasMap;
  $("#sync-button").disabled = !state.connected || !hasMap;
  if (!hasMap) return;

  $("#file-name").textContent = state.fileName || "Yüklenen DXF saha çizimi";
  const total = state.rows.reduce((sum, row) => sum + row.panels, 0);
  const scanned = state.rows.reduce((sum, row) => sum + row.scanned.filter((entry) => entry !== "fault").length, 0);
  const faults = state.rows.reduce((sum, row) => sum + row.scanned.filter((entry) => entry === "fault").length, 0);
  $("#file-summary").textContent = `${state.rows.length} sıra · ${total} panel`;
  $("#project-subtitle").textContent = `${state.fileName || "Saha çizimi"} · ${total} panel`;
  $("#project-status").innerHTML = '<span class="status-dot"></span> Harita yüklendi';
  $("#project-status").classList.add("connected");
  $("#scanned-count").textContent = scanned;
  $("#fault-count").textContent = faults;
  $("#row-count").textContent = state.rows.length;
  $("#panel-count").textContent = total;

  els.rows.replaceChildren();
  state.rows.forEach((row, rowIndex) => {
    const coords = tableAndRow(rowIndex);
    const rowNode = document.createElement("div");
    rowNode.className = "solar-row";
    const label = document.createElement("div");
    label.className = "row-label";
    label.innerHTML = `<strong>${coords.table}. Masa</strong>${coords.row}. Sıra · ${row.panels} panel`;
    label.addEventListener("click", () => selectRow(rowIndex));

    const panels = document.createElement("div");
    panels.className = "panels";
    panels.style.gridTemplateColumns = `repeat(${row.panels}, 44px)`;
    for (let i = 0; i < row.panels; i++) {
      const panel = document.createElement("button");
      panel.type = "button";
      panel.className = `panel ${row.scanned[i] || ""}`;
      panel.textContent = String(i + 1);
      panel.setAttribute("aria-label", `${coords.table}. Masa, ${coords.row}. Sıra, ${i + 1}. Panel`);
      if (state.start?.row === rowIndex && state.start?.panel === i) panel.classList.add("start-point");
      panel.addEventListener("pointerdown", (event) => beginHold(event, rowIndex, i));
      panel.addEventListener("pointermove", moveHold);
      panel.addEventListener("pointerup", endHold);
      panel.addEventListener("pointercancel", cancelHold);
      panel.addEventListener("click", () => openPanel(rowIndex, i));
      panels.append(panel);
    }
    const direction = document.createElement("span");
    direction.className = "robot-marker";
    direction.textContent = state.start?.row === rowIndex ? (state.direction === 1 ? "ROBOT →" : "← ROBOT") : "";
    rowNode.append(label, panels, direction);
    els.rows.append(rowNode);
  });
  $("#selection-label").textContent = state.selected
    ? `${tableAndRow(state.selected.row).table}. Masa · ${tableAndRow(state.selected.row).row}. Sıra · ${state.rows[state.selected.row].panels} panel`
    : "Bir sıraya dokunarak panel sayısını gör.";
  $("#robot-position").textContent = state.start
    ? `Başlangıç: ${tableAndRow(state.start.row).table}. Masa · ${tableAndRow(state.start.row).row}. Sıra · ${state.start.panel + 1}. Panel`
    : "Robot konumu: —";
}

function selectRow(index) {
  state.selected = { row: index };
  renderMap();
}

function beginHold(event, row, panel) {
  if (event.button !== undefined && event.button !== 0) return;
  event.preventDefault();
  state.holdStarted = false;
  state.dragDirection = 0;
  state.holdPoint = { x: event.clientX, y: event.clientY, row, panel };
  event.currentTarget.setPointerCapture?.(event.pointerId);
  state.holdTimer = setTimeout(() => {
    state.holdStarted = true;
    state.start = { row, panel };
    state.selected = { row };
    showToast("Başlangıç paneli seçildi. Parmağını sağa veya sola sürükle.");
  }, 2000);
}

function moveHold(event) {
  if (!state.holdPoint) return;
  if (!state.holdStarted && Math.hypot(event.clientX - state.holdPoint.x, event.clientY - state.holdPoint.y) > 14) {
    clearTimeout(state.holdTimer);
    state.holdPoint = null;
    return;
  }
  if (state.holdStarted) {
    const dx = event.clientX - state.holdPoint.x;
    if (Math.abs(dx) > 18) state.dragDirection = dx > 0 ? 1 : -1;
  }
}

function endHold() {
  clearTimeout(state.holdTimer);
  if (state.holdStarted) {
    if (state.dragDirection) state.direction = state.dragDirection;
    saveSession();
    renderMap();
    state.suppressClick = true;
    setTimeout(() => { state.suppressClick = false; }, 500);
    showToast(state.dragDirection ? `Hareket yönü ${state.direction === 1 ? "sağa" : "sola"} olarak ayarlandı.` : "Başlangıç paneli seçildi. Yön seçmek için basılı tutup sürükle.");
  }
  state.holdPoint = null;
  state.holdStarted = false;
}

function cancelHold() {
  clearTimeout(state.holdTimer);
  state.holdPoint = null;
  state.holdStarted = false;
}

function openPanel(row, panel) {
  if (state.suppressClick) {
    state.suppressClick = false;
    return;
  }
  if (state.holdStarted) return;
  state.selected = { row, panel };
  const coords = tableAndRow(row);
  $("#dialog-title").textContent = `${coords.table}. Masa · ${coords.row}. Sıra · ${panel + 1}. Panel`;
  const status = state.rows[row].scanned[panel];
  const temperature = state.rows[row].temperatureC?.[panel];
  $("#dialog-content").textContent = status === "fault"
    ? `Arızalı panel.${Number.isFinite(temperature) ? ` Ölçülen sıcaklık: ${temperature.toFixed(1)} °C.` : " Sıcaklık verisi yok."}`
    : status === "scanned"
      ? `Taranmış panel.${Number.isFinite(temperature) ? ` Ölçülen sıcaklık: ${temperature.toFixed(1)} °C.` : " Termal analiz verisi yok."}`
      : "Tarama bekleniyor. Bu panel için henüz robot verisi alınmadı.";
  const image = $("#dialog-image");
  const thermalPng = state.rows[row].thermalPngBase64?.[panel];
  image.hidden = !(typeof thermalPng === "string" && /^[A-Za-z0-9+/=]+$/.test(thermalPng) && thermalPng.length < 2_000_000);
  image.src = image.hidden ? "" : `data:image/png;base64,${thermalPng}`;
  els.dialog.showModal();
}

function markPanel(status) {
  if (!state.selected || state.selected.panel === undefined) return;
  const { row, panel } = state.selected;
  state.rows[row].scanned[panel] = status;
  saveSession();
  renderMap();
}

function setConnected(connected) {
  state.connected = connected;
  clearInterval(state.statusPollTimer);
  state.statusPollTimer = null;
  for (const id of ["connection-pill", "connection-status", "control-status"]) {
    const node = $(`#${id}`);
    node.classList.toggle("connected", connected);
    if (id === "connection-pill") $("#connection-label").textContent = connected ? "ESP32 bağlı" : "Bağlı değil";
    else node.innerHTML = `<span class="status-dot"></span>${connected ? "ESP32 bağlı" : "Bağlı değil"}`;
  }
  $("#control-notice").textContent = connected
    ? "ESP32 durum API'si yanıt verdi. Hareket butonlarını basılı tut; bıraktığında STOP komutu gönderilir."
    : "Robota bağlı değilsin. Önce Bağlantı ekranından ESP32 ağına bağlan.";
  $("#esp-status").textContent = connected ? "Wi-Fi API yanıtı alındı" : "Bağlantı yok";
  $("#disconnect").hidden = !connected;
  $("#verify-connection").hidden = connected;
  $("#sync-button").disabled = !connected || state.rows.length === 0;
  document.querySelectorAll(".control-command, [data-speed]").forEach((button) => {
    button.disabled = !connected;
  });
  if (connected) state.statusPollTimer = setInterval(refreshRobotStatus, 5000);
  else {
    state.activeMotion = null;
    $("#motors-status").textContent = "Durum verisi bekleniyor";
    $("#brush-status").textContent = "Durum verisi bekleniyor";
    $("#lasers-status").textContent = "Durum verisi bekleniyor";
  }
}

async function apiRequest(path, options = {}) {
  const base = $("#api-base").value.trim().replace(/\/+$/, "");
  let url;
  try {
    url = new URL(base);
  } catch {
    throw new Error("ESP32 adresini http://192.168.4.1 biçiminde gir.");
  }
  if (!["http:", "https:"].includes(url.protocol) || url.username || url.password) {
    throw new Error("ESP32 adresi http:// veya https:// ile başlamalı.");
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3500);
  try {
    const response = await fetch(`${base}${path}`, {
      cache: "no-store",
      mode: "cors",
      ...options,
      signal: controller.signal,
    });
    if (!response.ok) throw new Error(`ESP32 HTTP ${response.status} yanıtı verdi.`);
    return await response.json();
  } catch (error) {
    if (error.name === "AbortError") throw new Error("ESP32 yanıt vermedi (3,5 sn zaman aşımı).");
    if (error instanceof TypeError) {
      throw new Error("ESP32'ye ulaşılamadı. Telefonun robot Wi-Fi ağına bağlı olduğunu ve firmware CORS ayarını kontrol et.");
    }
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

function formatDeviceState(value, positive = "Bağlı", negative = "Bağlantı yok") {
  return value === true ? positive : value === false ? negative : "Veri yok";
}

function validateStatus(status) {
  if (!status || typeof status !== "object" || Array.isArray(status) || status.connected !== true) {
    throw new Error("ESP32 /status yanıtı beklenen JSON biçiminde değil veya cihaz bağlı değil.");
  }
}

function applyRobotStatus(status) {
  $("#motors-status").textContent = `${formatDeviceState(status.leftMotorConnected)} / ${formatDeviceState(status.rightMotorConnected)}`;
  $("#brush-status").textContent = formatDeviceState(status.brushMotorConnected);
  $("#lasers-status").textContent = `${formatDeviceState(status.frontLaserClear, "Temiz", "Engel")} / ${formatDeviceState(status.rearLaserClear, "Temiz", "Engel")}`;
  const battery = Number.isFinite(status.batteryPercent) ? ` · Pil ${Math.max(0, Math.min(100, status.batteryPercent))}%` : "";
  $("#connection-message").textContent = `ESP32 ${status.deviceId || "bağlı"}${battery}. Durum 5 sn'de bir yenilenir.`;
}

async function refreshRobotStatus() {
  if (!state.connected) return;
  try {
    const status = await apiRequest("/api/v1/status");
    validateStatus(status);
    applyRobotStatus(status);
  } catch (error) {
    setConnected(false);
    $("#connection-message").textContent = error.message;
    showToast(error.message);
  }
}

async function connectToRobot() {
  const button = $("#verify-connection");
  button.disabled = true;
  $("#connection-message").textContent = "ESP32 durum API'si aranıyor…";
  try {
    const status = await apiRequest("/api/v1/status");
    validateStatus(status);
    setConnected(true);
    applyRobotStatus(status);
    saveSession();
  } catch (error) {
    setConnected(false);
    $("#connection-message").textContent = error.message;
    showToast(error.message);
  } finally {
    button.disabled = false;
  }
}

async function sendCommand(command, leaseMs = 0) {
  if (!state.connected) return;
  try {
    const response = await apiRequest("/api/v1/commands", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ command, speed: state.speed, leaseMs }),
    });
    if (response.ok === false) throw new Error(response.message || "ESP32 komutu reddetti.");
    if (command === "stop") state.activeMotion = null;
  } catch (error) {
    setConnected(false);
    $("#connection-message").textContent = error.message;
    showToast(`Komut gönderilemedi: ${error.message}`);
  }
}

function stopMotion() {
  if (!state.activeMotion) return;
  state.activeMotion = null;
  void sendCommand("stop");
}

async function syncRobotRecords() {
  if (!state.connected || !state.rows.length) {
    showToast("Eksik verileri eşitlemeden önce saha DXF dosyasını yükle ve ESP32'ye bağlan.");
    return;
  }
  $("#sync-button").disabled = true;
  try {
    const query = new URLSearchParams({ after: state.lastSyncCursor });
    const result = await apiRequest(`/api/v1/sync?${query}`);
    if (!Array.isArray(result.records) || typeof result.cursor !== "string") {
      throw new Error("Eşitleme yanıtı hatalı biçimde geldi.");
    }
    let updated = 0;
    for (const record of result.records) {
      const rowIndex = Number(record.row) - 1;
      const panelIndex = Number(record.panel) - 1;
      if (!Number.isInteger(rowIndex) || !Number.isInteger(panelIndex) || !state.rows[rowIndex] ||
          panelIndex < 0 || panelIndex >= state.rows[rowIndex].panels ||
          !["scanned", "fault"].includes(record.status)) continue;
      const row = state.rows[rowIndex];
      row.scanned[panelIndex] = record.status;
      if (Number.isFinite(record.temperatureC)) {
        row.temperatureC ??= [];
        row.temperatureC[panelIndex] = record.temperatureC;
      }
      if (typeof record.thermalPngBase64 === "string" &&
          /^[A-Za-z0-9+/=]+$/.test(record.thermalPngBase64) && record.thermalPngBase64.length < 2_000_000) {
        row.thermalPngBase64 ??= [];
        row.thermalPngBase64[panelIndex] = record.thermalPngBase64;
      }
      updated++;
    }
    state.lastSyncCursor = result.cursor;
    saveSession();
    renderMap();
    showToast(`${updated} panel kaydı ESP32'den eşitlendi.`);
  } catch (error) {
    $("#connection-message").textContent = error.message;
    showToast(`Eşitleme tamamlanamadı: ${error.message}`);
  } finally {
    $("#sync-button").disabled = !state.connected || state.rows.length === 0;
  }
}

function initTabs() {
  document.querySelectorAll(".tab").forEach((tab) => tab.addEventListener("click", () => {
    document.querySelectorAll(".tab").forEach((item) => item.classList.toggle("active", item === tab));
    document.querySelectorAll(".view").forEach((view) => view.classList.toggle("active", view.id === `view-${tab.dataset.view}`));
  }));
}

$("#upload-button").addEventListener("click", () => els.upload.click());
$("#empty-upload").addEventListener("click", () => els.upload.click());
$("#replace-file").addEventListener("click", () => els.upload.click());
els.upload.addEventListener("change", (event) => loadCadFile(event.target.files?.[0]));
$("#table-count").addEventListener("change", (event) => {
  state.tableRows = Number(event.target.value);
  saveSession();
  renderMap();
});
$("#zoom-in").addEventListener("click", () => {
  state.zoom = Math.min(1.8, state.zoom + 0.15);
  els.rows.style.transform = `scale(${state.zoom})`;
  els.rows.style.transformOrigin = "top left";
});
$("#zoom-out").addEventListener("click", () => {
  state.zoom = Math.max(.65, state.zoom - 0.15);
  els.rows.style.transform = `scale(${state.zoom})`;
  els.rows.style.transformOrigin = "top left";
});
$("#mark-fault").addEventListener("click", (event) => { event.preventDefault(); markPanel("fault"); els.dialog.close(); });
$("#mark-scanned").addEventListener("click", (event) => { event.preventDefault(); markPanel("scanned"); els.dialog.close(); });
$("#verify-connection").addEventListener("click", () => {
  void connectToRobot();
});
$("#api-base").addEventListener("change", () => {
  state.apiBaseUrl = $("#api-base").value.trim();
  if (state.connected) setConnected(false);
  saveSession();
});
$("#disconnect").addEventListener("click", () => {
  stopMotion();
  setConnected(false);
});
$("#sync-button").addEventListener("click", () => void syncRobotRecords());
document.querySelectorAll(".control-command").forEach((button) => {
  const command = button.dataset.command;
  if (command === "stop" || command === "resume") {
    button.addEventListener("click", () => void sendCommand(command));
    return;
  }
  button.addEventListener("pointerdown", (event) => {
    if (!state.connected || state.activeMotion) return;
    event.preventDefault();
    button.setPointerCapture?.(event.pointerId);
    state.activeMotion = command;
    void sendCommand(command, 5000);
  });
  button.addEventListener("pointerup", stopMotion);
  button.addEventListener("pointercancel", stopMotion);
  button.addEventListener("lostpointercapture", stopMotion);
});
window.addEventListener("blur", stopMotion);
document.querySelectorAll("[data-speed]").forEach((button) => button.addEventListener("click", () => {
  state.speed = button.dataset.speed;
  document.querySelectorAll("[data-speed]").forEach((item) => item.classList.toggle("selected", item === button));
  saveSession();
}));
$("#report-button").addEventListener("click", () => showToast("PDF raporu oluşturma, ESP32 termal veri akışı ve Türkçe font kaynağı tanımlanınca etkinleştirilecek."));
$("#reset-button").addEventListener("click", () => {
  if (!window.confirm("Günlük tarama verileri yedeklenerek sıfırlansın mı?")) return;
  const backup = new Blob([JSON.stringify({ ...state, backupAt: new Date().toISOString() }, null, 2)], { type: "application/json" });
  const link = document.createElement("a");
  link.href = URL.createObjectURL(backup);
  link.download = `cim-enerji-yedek-${new Date().toISOString().slice(0, 10)}.json`;
  link.click();
  URL.revokeObjectURL(link.href);
  state.rows.forEach((row) => {
    row.scanned = [];
    row.temperatureC = [];
    row.thermalPngBase64 = [];
  });
  saveSession();
  renderMap();
});

initTabs();
restoreSession();
