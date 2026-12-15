// Hover layer for the version adoption chart on the package versions page. The
// page is controller rendered, so the chart is wired up with delegated events.

const chartData = new WeakMap();

function dataFor(chart) {
  if (!chartData.has(chart)) {
    chartData.set(chart, JSON.parse(chart.dataset.adoptionChart));
  }
  return chartData.get(chart);
}

function tooltipRow(group, share) {
  const row = document.createElement("div");
  row.className = "flex items-center gap-2 tabular-nums";

  const swatch = document.createElement("span");
  swatch.className = `inline-block size-2 shrink-0 rounded-sm ${group.swatch}`;

  const label = document.createElement("span");
  label.className = "flex-1 font-mono";
  label.textContent = group.label;

  const value = document.createElement("span");
  value.textContent = share;

  row.append(swatch, label, value);
  return row;
}

function showDay(chart, clientX) {
  const data = dataFor(chart);
  const plot = chart.querySelector("[data-adoption-plot]").getBoundingClientRect();
  const count = data.days.length;
  const fraction = (clientX - plot.left) / plot.width;

  if (fraction < 0 || fraction > 1) {
    hideDay(chart);
    return;
  }

  const index = Math.round(fraction * (count - 1));
  const dayX = (index / Math.max(count - 1, 1)) * plot.width;

  const crosshair = chart.querySelector("[data-adoption-crosshair]");
  crosshair.setAttribute("x1", dayX);
  crosshair.setAttribute("x2", dayX);
  crosshair.setAttribute("visibility", "visible");

  const tooltip = chart.querySelector("[data-adoption-tooltip]");
  const title = document.createElement("div");
  title.className = "mb-1 font-semibold";
  title.textContent = data.days[index];
  // A version that wasn't published yet on that day has "–" and no row.
  const rows = data.groups
    .filter((group) => group.shares[index] !== "–")
    .map((group) => tooltipRow(group, group.shares[index]));
  tooltip.replaceChildren(title, ...rows);
  tooltip.classList.remove("hidden");

  const left = dayX > plot.width * 0.6 ? dayX - tooltip.offsetWidth - 12 : dayX + 12;
  tooltip.style.left = `${left}px`;
}

function hideDay(chart) {
  chart.querySelector("[data-adoption-crosshair]").setAttribute("visibility", "hidden");
  chart.querySelector("[data-adoption-tooltip]").classList.add("hidden");
}

function highlight(legendItem, on) {
  const index = legendItem.dataset.adoptionLegend;
  const chart = legendItem.parentElement.previousElementSibling;

  chart.querySelectorAll("[data-band]").forEach((band) => {
    band.classList.toggle("opacity-20", on && band.dataset.band !== index);
  });
}

document.addEventListener("pointermove", (e) => {
  const chart = e.target instanceof Element && e.target.closest("[data-adoption-chart]");
  if (chart) showDay(chart, e.clientX);
});

document.addEventListener("pointerout", (e) => {
  if (!(e.target instanceof Element)) return;

  const chart = e.target.closest("[data-adoption-chart]");
  const to = e.relatedTarget instanceof Element ? e.relatedTarget.closest("[data-adoption-chart]") : null;
  if (chart && chart !== to) hideDay(chart);

  const legendItem = e.target.closest("[data-adoption-legend]");
  const toLegend = e.relatedTarget instanceof Element ? e.relatedTarget.closest("[data-adoption-legend]") : null;
  if (legendItem && legendItem !== toLegend) highlight(legendItem, false);
});

document.addEventListener("pointerover", (e) => {
  const legendItem = e.target instanceof Element && e.target.closest("[data-adoption-legend]");
  if (legendItem) highlight(legendItem, true);
});
