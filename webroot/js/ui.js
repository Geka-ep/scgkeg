/* SCGKEG WebUI controller
 * Author: GEKA (@GEKA_EP)
 * Channel: https://t.me/SCGKEG
 */

import api from "./api.js";

const $ = id => document.getElementById(id);
const all = selector => [...document.querySelectorAll(selector)];

function showNotice(message, kind = "") {
  const notice = $("notice");
  if (!notice) return;
  notice.textContent = message || "";
  notice.className = `notice ${kind}`;
  notice.hidden = !message;
}

function setText(id, value) {
  const element = $(id);
  if (element) element.textContent = value == null || value === "" ? "—" : String(value);
}

function parseRows(text) {
  const value = String(text || "").trim();
  return value ? value.split(/\r?\n/).filter(Boolean).map(row => row.split("|")) : [];
}

function setBusy(button, busy) {
  if (!button) return;
  button.disabled = busy;
  if (busy) button.dataset.previousText = button.textContent;
  button.textContent = busy ? "Working…" : (button.dataset.previousText || button.textContent);
}

function parseSavedLimit(status) {
  const match = String(status).match(/Saved policy:\s*(\d+)/i);
  return match ? `${match[1]} kps` : "None";
}

export function activateTab(name) {
  all(".tab").forEach(tab => tab.classList.toggle("active", tab.dataset.tab === name));
  all("section, .view").forEach(section => section.classList.toggle("active", section.id === name));
}

export async function refreshDashboard() {
  try {
    const [iface, qos, devices] = await Promise.all([
      api.interfaceName(),
      api.qosStatus(),
      api.devices()
    ]);
    setText("iface", iface || "<none>");
    setText("limit", parseSavedLimit(qos));
    setText("deviceCount", Math.max(0, devices.length - 1));
    const service = $("serviceState");
    if (service) service.innerHTML = '<span class="dot good status-dot good"></span>Available';
    return { iface, qos, devices };
  } catch (error) {
    const service = $("serviceState");
    if (service) service.innerHTML = '<span class="dot bad status-dot bad"></span>Unavailable';
    showNotice(error.message, "error");
    throw error;
  }
}

export async function refreshDevices() {
  try {
    const rows = await api.devices({ refresh: true });
    const body = $("deviceRows");
    if (!body) return rows;
    body.replaceChildren();
    if (rows.length < 2) {
      body.innerHTML = '<tr><td colspan="7">No device records.</td></tr>';
      return rows;
    }
    rows.slice(1).forEach(row => {
      const [id, ip, mac, state, iface, policy] = row;
      const tr = document.createElement("tr");
      [id, ip, mac, state, iface, policy].forEach(value => {
        const td = document.createElement("td");
        td.textContent = value || "—";
        tr.appendChild(td);
      });
      const action = document.createElement("td");
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = "Remove";
      button.disabled = !ip;
      button.addEventListener("click", async () => {
        setBusy(button, true);
        try {
          await api.removeDevice(ip);
          showNotice("Device policy removed.", "ok");
          await refreshDevices();
        } catch (error) {
          showNotice(error.message, "error");
        } finally {
          setBusy(button, false);
        }
      });
      action.appendChild(button);
      tr.appendChild(action);
      body.appendChild(tr);
    });
    return rows;
  } catch (error) {
    showNotice(error.message, "error");
    throw error;
  }
}

export async function refreshAnalytics() {
  try {
    const [status, daily] = await Promise.all([
      api.analyticsStatus(),
      api.analyticsHistory("daily")
    ]);
    setText("analyticsStatus", status || "No samples.");
    setText("dailyHistory", daily || "No daily history.");
    return { status, daily };
  } catch (error) {
    showNotice(error.message, "error");
    throw error;
  }
}

export async function refreshAdministration() {
  try {
    const [qos, logs] = await Promise.all([api.qosStatus(), api.logs(200)]);
    setText("qosStatus", qos || "No QoS diagnostics.");
    setText("serviceLog", logs || "No service log.");
    return { qos, logs };
  } catch (error) {
    showNotice(error.message, "error");
    throw error;
  }
}

export function bindGlobalControls() {
  all("[data-rate]").forEach(button => {
    button.addEventListener("click", () => { const input = $("rate"); if (input) input.value = button.dataset.rate; });
  });
  $("apply")?.addEventListener("click", async event => {
    const button = event.currentTarget;
    const rate = $("rate")?.value.trim();
    if (!rate) return showNotice("Enter a rate first.", "error");
    setBusy(button, true);
    try { await api.applyGlobal(rate); showNotice("Global policy applied and verified.", "ok"); await refreshDashboard(); }
    catch (error) { showNotice(error.message, "error"); }
    finally { setBusy(button, false); }
  });
  $("clearGlobal")?.addEventListener("click", async event => {
    const button = event.currentTarget;
    setBusy(button, true);
    try { await api.clearGlobal(); showNotice("Global policy cleared.", "ok"); await refreshDashboard(); }
    catch (error) { showNotice(error.message, "error"); }
    finally { setBusy(button, false); }
  });
}

export function bindNavigation() {
  all(".tab").forEach(tab => tab.addEventListener("click", async () => {
    const name = tab.dataset.tab;
    activateTab(name);
    try {
      if (name === "dashboard") await refreshDashboard();
      if (name === "devices") await refreshDevices();
      if (name === "analytics") await refreshAnalytics();
      if (name === "admin") await refreshAdministration();
    } catch (_) { /* refresh functions already display diagnostics */ }
  }));
}

export function bindRefreshControls() {
  $("refreshDevices")?.addEventListener("click", () => refreshDevices().catch(() => {}));
  $("refreshAnalytics")?.addEventListener("click", () => refreshAnalytics().catch(() => {}));
  $("refreshLog")?.addEventListener("click", () => refreshAdministration().catch(() => {}));
  $("clearDevices")?.addEventListener("click", async event => {
    const button = event.currentTarget;
    setBusy(button, true);
    try { await api.clearDevices(); showNotice("Device policies cleared.", "ok"); await refreshDevices(); }
    catch (error) { showNotice(error.message, "error"); }
    finally { setBusy(button, false); }
  });
}

export async function initUI() {
  bindNavigation();
  bindGlobalControls();
  bindRefreshControls();
  try { await refreshDashboard(); } catch (_) { /* visible notice is sufficient */ }
}

if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", () => initUI());
else initUI();
