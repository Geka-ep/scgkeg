/* SCGKEG WebUI API client
 * Author: GEKA (@GEKA_EP)
 * Channel: https://t.me/SCGKEG
 *
 * All privileged operations are delegated to fixed module scripts. User input
 * is validated before it becomes an argument, and shell arguments are quoted.
 */

const MODULE_ID = "scgkeg";
const MODULE_DIR = `/data/adb/modules/${MODULE_ID}`;
const SCRIPT_DIR = `${MODULE_DIR}/scripts`;

let execFunction = null;

function shellQuote(value) {
  return `'${String(value).replaceAll("'", "'\\''")}'`;
}

function assertRate(rate) {
  const value = String(rate ?? "").trim();
  if (!/^[0-9]+[kKmM]?$/.test(value)) {
    throw new Error("Invalid rate. Use a value such as 512 or 1M.");
  }
  return value;
}

function assertIPv4(ip) {
  const value = String(ip ?? "").trim();
  if (!/^[0-9]{1,3}(\.[0-9]{1,3}){3}$/.test(value)) {
    throw new Error("A valid IPv4 address is required.");
  }
  const octets = value.split(".").map(Number);
  if (octets.some(octet => octet < 0 || octet > 255)) {
    throw new Error("IPv4 address contains an invalid octet.");
  }
  return value;
}

function assertInterface(iface) {
  const value = String(iface ?? "").trim();
  if (value && !/^[A-Za-z0-9_.:-]+$/.test(value)) {
    throw new Error("Invalid network interface name.");
  }
  return value;
}

async function getExec() {
  if (execFunction) return execFunction;

  try {
    const moduleApi = await import("kernelsu");
    if (typeof moduleApi.exec === "function") execFunction = moduleApi.exec;
  } catch (_) {
    // The fallback below supports compatible manager bridges.
  }

  if (!execFunction && globalThis.ksu && typeof globalThis.ksu.exec === "function") {
    execFunction = globalThis.ksu.exec.bind(globalThis.ksu);
  }

  if (!execFunction) {
    throw new Error("KernelSU WebUI exec API is unavailable. Open this page from KernelSU Manager.");
  }
  return execFunction;
}

async function execute(command) {
  const exec = await getExec();
  const result = await exec(command);
  if (result && typeof result === "object") {
    const errno = Number(result.errno || 0);
    if (errno !== 0) throw new Error(result.stderr || `Backend command failed (${errno}).`);
    return String(result.stdout || "");
  }
  return String(result || "");
}

async function script(name, args = []) {
  const allowed = new Set([
    "hotspot.sh",
    "qos_engine.sh",
    "device_manager.sh",
    "analytics.sh",
    "database.sh"
  ]);
  if (!allowed.has(name)) throw new Error("Unsupported backend script.");
  const command = ["/system/bin/sh", `${SCRIPT_DIR}/${name}`, ...args.map(shellQuote)].join(" ");
  return execute(command);
}

function records(text) {
  const lines = String(text || "").trim();
  return lines ? lines.split(/\r?\n/).filter(Boolean).map(line => line.split("|")) : [];
}

export const api = {
  async interfaceName() {
    return (await script("hotspot.sh", ["detect"])).trim();
  },

  async hotspotStatus() {
    return script("hotspot.sh", ["status"]);
  },

  async qosStatus() {
    return script("qos_engine.sh", ["status"]);
  },

  async applyGlobal(rate, iface = "") {
    const args = ["apply-global", assertRate(rate)];
    const validatedIface = assertInterface(iface);
    if (validatedIface) args.push(validatedIface);
    return script("qos_engine.sh", args);
  },

  async clearGlobal() {
    return script("qos_engine.sh", ["clear-global"]);
  },

  async devices({ refresh = false } = {}) {
    if (refresh) await script("device_manager.sh", ["refresh"]);
    const output = await script("device_manager.sh", ["list"]);
    return records(output);
  },

  async applyDevice(ip, rate, iface = "") {
    const args = ["apply", assertIPv4(ip), assertRate(rate)];
    const validatedIface = assertInterface(iface);
    if (validatedIface) args.push(validatedIface);
    return script("device_manager.sh", args);
  },

  async removeDevice(ip) {
    return script("device_manager.sh", ["remove", assertIPv4(ip)]);
  },

  async clearDevices() {
    return script("device_manager.sh", ["clear"]);
  },

  async analyticsStatus() {
    return script("analytics.sh", ["status"]);
  },

  async analyticsHistory(format = "daily") {
    if (!['daily', 'raw'].includes(format)) throw new Error("Unsupported history format.");
    return script("analytics.sh", ["history", format]);
  },

  async refreshAnalytics() {
    return script("analytics.sh", ["sample"]);
  },

  async logs(lines = 200) {
    const count = Number(lines);
    if (!Number.isInteger(count) || count < 1 || count > 1000) throw new Error("Invalid log line count.");
    return execute(`/system/bin/tail -n ${count} /data/adb/ksu/scgkeg/log/service.log 2>/dev/null || true`);
  },

  async databaseBackup() {
    return script("database.sh", ["backup"]);
  }
};

export { assertRate, assertIPv4, assertInterface, records };
export default api;
