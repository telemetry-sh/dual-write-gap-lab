const defaults = {
  orders_per_second: 80,
  minutes: 15,
  database_failure_percent: 2,
  publish_failure_percent: 5,
  acknowledgement_loss_percent: 3,
  relay_batch_size: 500,
  relay_interval_seconds: 5,
  relay_pause_seconds: 45,
  consumer_dedupe_minutes: 60,
  publish_retries: 3,
  alert_age_seconds: 30,
};

const percentFields = new Set([
  "database_failure_percent",
  "publish_failure_percent",
  "acknowledgement_loss_percent",
]);
const secondsFields = new Set([
  "relay_interval_seconds",
  "relay_pause_seconds",
  "alert_age_seconds",
]);
const form = document.querySelector("#controls");
let model = null;
let selectedKey = "database_then_broker";
let requestSequence = 0;

function number(value, digits = 0) {
  return new Intl.NumberFormat("en-US", {
    minimumFractionDigits: digits,
    maximumFractionDigits: digits,
  }).format(value);
}

function compact(value) {
  return new Intl.NumberFormat("en-US", {
    notation: "compact",
    maximumFractionDigits: 1,
  }).format(value);
}

function duration(seconds) {
  if (seconds < 60) return `${number(seconds)}s`;
  return `${number(seconds / 60, seconds % 60 === 0 ? 0 : 1)}m`;
}

function updateOutputs() {
  for (const input of form.querySelectorAll("input")) {
    const value = Number(input.value);
    let suffix = "";
    if (percentFields.has(input.name)) suffix = "%";
    if (secondsFields.has(input.name)) suffix = "s";
    if (input.name === "minutes" || input.name === "consumer_dedupe_minutes") {
      suffix = "m";
    }
    document.querySelector(`#${input.id}-value`).textContent =
      `${number(value, value % 1 ? 1 : 0)}${suffix}`;
  }
}

function queryString() {
  const query = new URLSearchParams();
  for (const input of form.querySelectorAll("input")) {
    query.set(input.name, input.value);
  }
  return query.toString();
}

function svg(name, attributes = {}) {
  const element = document.createElementNS("http://www.w3.org/2000/svg", name);
  for (const [key, value] of Object.entries(attributes)) {
    element.setAttribute(key, value);
  }
  return element;
}

function text(textContent, x, y, className, anchor = "start") {
  const element = svg("text", {
    x,
    y,
    class: className,
    "text-anchor": anchor,
  });
  element.textContent = textContent;
  return element;
}

function renderChart(strategy) {
  const chart = document.querySelector("#handoff-chart");
  chart.replaceChildren();
  const series = strategy.series;
  const left = 62;
  const right = 980;
  const top = 25;
  const flowBottom = 270;
  const backlogTop = 294;
  const backlogBottom = 360;
  const maxFlow = Math.max(
    ...series.flatMap((point) => [
      point.database_commits,
      point.consumer_effects,
      point.broker_deliveries,
    ]),
    1,
  );
  const maxDepth = Math.max(...series.map((point) => point.outbox_depth), 1);
  const maxSecond = series.at(-1).second;
  const x = (second) => left + (second / maxSecond) * (right - left);
  const y = (value) => flowBottom - (value / maxFlow) * (flowBottom - top);
  const columnWidth = Math.max(3, (right - left) / series.length - 2);

  for (let grid = 0; grid <= 4; grid += 1) {
    const value = (maxFlow * grid) / 4;
    const gridY = y(value);
    chart.append(
      svg("line", {
        x1: left,
        x2: right,
        y1: gridY,
        y2: gridY,
        class: "chart-grid",
      }),
      text(compact(value), 6, gridY + 5, "chart-label"),
    );
  }

  for (const point of series) {
    if (point.relay_paused) {
      chart.append(
        svg("rect", {
          x: x(point.second) - columnWidth / 2,
          y: top,
          width: columnWidth,
          height: flowBottom - top,
          class: "pause-band",
        }),
      );
    }
    const depthHeight = (point.outbox_depth / maxDepth) * (backlogBottom - backlogTop);
    chart.append(
      svg("rect", {
        x: x(point.second) - columnWidth / 2,
        y: backlogBottom - depthHeight,
        width: columnWidth,
        height: depthHeight,
        class: "backlog-bar",
      }),
    );
  }

  const path = (field) =>
    series
      .map(
        (point, index) =>
          `${index === 0 ? "M" : "L"} ${x(point.second)} ${y(point[field])}`,
      )
      .join(" ");

  chart.append(
    svg("path", {
      d: path("database_commits"),
      class: "database-line",
    }),
    svg("path", {
      d: path("consumer_effects"),
      class: "effect-line",
    }),
    text(`${compact(maxDepth)} peak`, 6, 345, "chart-label"),
  );
}

function renderTabs() {
  const tabs = document.querySelector("#strategy-tabs");
  const buttons = model.strategies.map((strategy, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.role = "tab";
    button.id = `tab-${strategy.key}`;
    button.className = "strategy-tab";
    button.setAttribute("aria-selected", String(strategy.key === selectedKey));
    button.setAttribute("aria-controls", "strategy-panel");
    button.tabIndex = strategy.key === selectedKey ? 0 : -1;
    button.textContent = `${String(index + 1).padStart(2, "0")} / ${strategy.name}`;
    button.addEventListener("click", () => {
      selectedKey = strategy.key;
      render();
    });
    return button;
  });
  tabs.replaceChildren(...buttons);

  tabs.onkeydown = (event) => {
    if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
    event.preventDefault();
    const current = model.strategies.findIndex((strategy) => strategy.key === selectedKey);
    let next = current;
    if (event.key === "ArrowLeft") next = (current - 1 + buttons.length) % buttons.length;
    if (event.key === "ArrowRight") next = (current + 1) % buttons.length;
    if (event.key === "Home") next = 0;
    if (event.key === "End") next = buttons.length - 1;
    selectedKey = model.strategies[next].key;
    render();
    document.querySelector(`#tab-${selectedKey}`).focus();
  };
}

function renderComparison() {
  const grid = document.querySelector("#comparison-grid");
  grid.replaceChildren(
    ...model.strategies.map((strategy, index) => {
      const metrics = strategy.metrics;
      const card = document.createElement("article");
      card.className = `comparison-card${strategy.recommended ? " is-recommended" : ""}`;
      const sequence = document.createElement("span");
      sequence.className = "comparison-number";
      sequence.textContent = String(index + 1).padStart(2, "0");
      const heading = document.createElement("h3");
      heading.textContent = strategy.name;
      const copy = document.createElement("p");
      copy.textContent = strategy.tradeoff;
      const fidelity = document.createElement("strong");
      fidelity.className = "comparison-fidelity";
      fidelity.textContent = `${number(metrics.event_fidelity_percent, 2)}%`;
      const fidelityLabel = document.createElement("span");
      fidelityLabel.className = "comparison-label";
      fidelityLabel.textContent = "event fidelity";
      const stats = document.createElement("div");
      stats.className = "comparison-stats";
      for (const [label, value] of [
        ["missing", compact(metrics.missing_events)],
        ["phantom", compact(metrics.phantom_events)],
        ["duplicate effects", compact(metrics.duplicate_effects)],
        ["detection", duration(metrics.detection_delay_seconds)],
      ]) {
        const row = document.createElement("span");
        const name = document.createElement("small");
        name.textContent = label;
        const data = document.createElement("b");
        data.textContent = value;
        row.append(name, data);
        stats.append(row);
      }
      card.append(sequence, heading, copy, fidelity, fidelityLabel, stats);
      return card;
    }),
  );
}

function renderLedger(strategy) {
  const body = document.querySelector("#order-ledger");
  body.replaceChildren(
    ...strategy.ledger.map((entry) => {
      const row = document.createElement("tr");
      row.dataset.state = entry.state;
      const values = [
        entry.order_id,
        entry.database,
        entry.outbox,
        entry.publish_attempts,
        entry.broker_deliveries,
        entry.consumer_effects,
        entry.state,
        `${entry.trace_id.slice(0, 12)}…`,
      ];
      for (const value of values) {
        const cell = document.createElement("td");
        cell.textContent = value;
        row.append(cell);
      }
      return row;
    }),
  );
  document.querySelector("#ledger-policy").textContent =
    `sample orders / ${strategy.name}`;
}

function render() {
  if (!model) return;
  const strategy =
    model.strategies.find((candidate) => candidate.key === selectedKey) ??
    model.strategies[0];
  selectedKey = strategy.key;
  const metrics = strategy.metrics;

  renderTabs();
  document.querySelector("#strategy-panel").setAttribute(
    "aria-labelledby",
    `tab-${strategy.key}`,
  );
  document.querySelector("#strategy-kicker").textContent = strategy.kicker;
  document.querySelector("#strategy-name").textContent = strategy.name;
  document.querySelector("#strategy-description").textContent =
    `${strategy.description} ${strategy.tradeoff}`;
  document.querySelector("#recommended").hidden = !strategy.recommended;
  document.querySelector("#fidelity").textContent =
    `${number(metrics.event_fidelity_percent, 2)}%`;
  document.querySelector("#missing").textContent = compact(metrics.missing_events);
  document.querySelector("#phantom").textContent = compact(metrics.phantom_events);
  document.querySelector("#duplicates").textContent =
    compact(metrics.duplicate_effects);
  document.querySelector("#pending").textContent =
    compact(metrics.pending_outbox_rows);
  document.querySelector("#max-depth").textContent =
    compact(metrics.max_outbox_depth);
  document.querySelector("#max-age").textContent =
    duration(metrics.max_outbox_age_seconds);
  document.querySelector("#detection").textContent =
    duration(metrics.detection_delay_seconds);
  document.querySelector("#coverage").textContent =
    `${number(metrics.diagnostic_coverage_percent)}%`;
  document.querySelector("#recovery").textContent =
    duration(metrics.recovery_seconds);
  renderChart(strategy);
  renderComparison();
  renderLedger(strategy);
}

async function refresh() {
  const request = ++requestSequence;
  try {
    const response = await fetch(`/api/simulate?${queryString()}`, {
      headers: { Accept: "application/json" },
    });
    if (!response.ok) throw new Error(`model returned ${response.status}`);
    const nextModel = await response.json();
    if (request !== requestSequence) return;
    model = nextModel;
    render();
  } catch (error) {
    if (request !== requestSequence) return;
    document.querySelector("#strategy-name").textContent = "Model unavailable";
    document.querySelector("#strategy-description").textContent =
      error instanceof Error ? error.message : String(error);
  }
}

let debounce;
form.addEventListener("input", () => {
  updateOutputs();
  window.clearTimeout(debounce);
  debounce = window.setTimeout(refresh, 90);
});

document.querySelector("#reset").addEventListener("click", () => {
  for (const [name, value] of Object.entries(defaults)) {
    form.elements.namedItem(name).value = value;
  }
  selectedKey = "database_then_broker";
  updateOutputs();
  refresh();
});

updateOutputs();
refresh();
