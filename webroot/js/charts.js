/* SCGKEG WebUI charts
 * Author: GEKA (@GEKA_EP)
 * Channel: https://t.me/SCGKEG
 *
 * Dependency-free canvas renderer. It accepts analytics.daily rows in the
 * format: timestamp|day|interface|rx_bytes|tx_bytes|elapsed_seconds.
 */

const COLORS = {
  panel: "#111827",
  grid: "#26344d",
  text: "#91a0b8",
  rx: "#4f9cff",
  tx: "#30c48d"
};

function parseHistory(text) {
  return String(text || "").trim().split(/\r?\n/).filter(Boolean).map(line => {
    const [timestamp, day, iface, rx, tx, elapsed] = line.split("|");
    const seconds = Number(elapsed);
    return { timestamp: Number(timestamp), day, iface, rx: Number(rx), tx: Number(tx), elapsed: seconds > 0 ? seconds : 1 };
  }).filter(row => Number.isFinite(row.timestamp) && Number.isFinite(row.rx) && Number.isFinite(row.tx));
}

function formatRate(bytes, elapsed) {
  const bits = Math.max(0, bytes) * 8 / Math.max(1, elapsed);
  if (bits >= 1000000) return `${(bits / 1000000).toFixed(1)} Mb/s`;
  if (bits >= 1000) return `${(bits / 1000).toFixed(1)} kb/s`;
  return `${Math.round(bits)} b/s`;
}

function canvasFor(container) {
  if (container instanceof HTMLCanvasElement) return container;
  if (!(container instanceof HTMLElement)) return null;
  let canvas = container.querySelector("canvas[data-scgkeg-chart]");
  if (!canvas) {
    canvas = document.createElement("canvas");
    canvas.dataset.scgkegChart = "true";
    canvas.setAttribute("role", "img");
    canvas.setAttribute("aria-label", "SCGKEG traffic history chart");
    canvas.style.width = "100%";
    canvas.style.height = "240px";
    container.replaceChildren(canvas);
  }
  return canvas;
}

function resizeCanvas(canvas) {
  const ratio = globalThis.devicePixelRatio || 1;
  const width = Math.max(320, canvas.clientWidth || 640);
  const height = Math.max(180, canvas.clientHeight || 240);
  if (canvas.width !== width * ratio || canvas.height !== height * ratio) {
    canvas.width = width * ratio;
    canvas.height = height * ratio;
  }
  const context = canvas.getContext("2d");
  context.setTransform(ratio, 0, 0, ratio, 0, 0);
  return { context, width, height };
}

export function renderTrafficChart(container, history) {
  const canvas = canvasFor(container);
  if (!canvas) return;
  const { context: ctx, width, height } = resizeCanvas(canvas);
  const rows = Array.isArray(history) ? history : parseHistory(history);
  ctx.clearRect(0, 0, width, height);
  ctx.fillStyle = COLORS.panel;
  ctx.fillRect(0, 0, width, height);

  const margin = { top: 24, right: 18, bottom: 32, left: 58 };
  const chartWidth = Math.max(1, width - margin.left - margin.right);
  const chartHeight = Math.max(1, height - margin.top - margin.bottom);
  const values = rows.flatMap(row => [row.rx * 8 / row.elapsed, row.tx * 8 / row.elapsed]);
  const max = Math.max(1, ...values);
  const x = index => margin.left + (rows.length <= 1 ? chartWidth / 2 : index * chartWidth / (rows.length - 1));
  const y = value => margin.top + chartHeight - (value / max) * chartHeight;

  ctx.font = "12px system-ui, sans-serif";
  ctx.lineWidth = 1;
  ctx.strokeStyle = COLORS.grid;
  ctx.fillStyle = COLORS.text;
  for (let i = 0; i <= 4; i += 1) {
    const value = max * i / 4;
    const py = y(value);
    ctx.beginPath(); ctx.moveTo(margin.left, py); ctx.lineTo(width - margin.right, py); ctx.stroke();
    ctx.fillText(formatRate(value, 1), 5, py + 4);
  }

  function line(key, color) {
    if (!rows.length) return;
    ctx.beginPath();
    rows.forEach((row, index) => { const value = row[key] * 8 / row.elapsed; if (index === 0) ctx.moveTo(x(index), y(value)); else ctx.lineTo(x(index), y(value)); });
    ctx.strokeStyle = color; ctx.lineWidth = 2; ctx.stroke();
  }
  line("rx", COLORS.rx); line("tx", COLORS.tx);

  ctx.fillStyle = COLORS.rx; ctx.fillRect(width - 125, 9, 10, 10); ctx.fillText("RX", width - 109, 18);
  ctx.fillStyle = COLORS.tx; ctx.fillRect(width - 75, 9, 10, 10); ctx.fillText("TX", width - 59, 18);
  if (!rows.length) { ctx.fillStyle = COLORS.text; ctx.fillText("No traffic history", margin.left, margin.top + chartHeight / 2); }
}

export function historyRows(text) {
  return parseHistory(text);
}

export function latestRates(text) {
  const rows = parseHistory(text);
  const row = rows.at(-1);
  return row ? { rx: formatRate(row.rx, row.elapsed), tx: formatRate(row.tx, row.elapsed), timestamp: row.timestamp } : null;
}

export function bindResponsiveChart(container, historyProvider) {
  const draw = async () => {
    const history = typeof historyProvider === "function" ? await historyProvider() : historyProvider;
    renderTrafficChart(container, history);
  };
  draw().catch(() => renderTrafficChart(container, []));
  globalThis.addEventListener("resize", () => { renderTrafficChart(container, historyProvider); });
  return draw;
}
