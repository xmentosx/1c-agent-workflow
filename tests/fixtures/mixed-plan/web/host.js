// The page is self-contained. A managed form may bind it once, after WebKit is ready.
let connected = false;
window.itlPlanReady = () => connected;
let revision = 0;
let nextRequest = 0;
let pending = null;
const periods = (rows) => rows.map((row) => row.slice(1, 3));
window.itlPlanOpen = function (serialized) {
  if (connected || changed()) return false;
  const msg = JSON.parse(serialized);
  if (msg.protocol !== 1 || !Number.isSafeInteger(msg.revision) || msg.revision < 0) return false;
  if (msg.periods !== null) {
    if (
      !Array.isArray(msg.periods) ||
      msg.periods.length !== initial.length ||
      !msg.periods.every(
        (p) =>
          Array.isArray(p) &&
          p.length === 2 &&
          Number.isInteger(p[0]) &&
          Number.isInteger(p[1]) &&
          p[0] >= day0 &&
          p[1] >= 1 &&
          p[0] + p[1] <= day0 + N,
      )
    )
      return false;
    saved = initial.map((row, i) => [row[0], msg.periods[i][0], msg.periods[i][1], row[3]]);
  }
  revision = msg.revision;
  connected = true;
  tasks = clone(saved);
  render();
  return true;
};
el('save').onclick = () => {
  if (!changed() || pending) return;
  if (!connected) {
    saved = clone(tasks);
    render();
    info('Сохранено в макете до закрытия страницы');
    return;
  }
  pending = { protocol: 1, request: ++nextRequest, revision, periods: periods(tasks) };
  sync();
};
window.itlPlanTake = () => (pending ? JSON.stringify(pending) : '');
window.itlPlanAck = function (serialized) {
  const ack = JSON.parse(serialized);
  if (!pending || ack.protocol !== 1 || ack.request !== pending.request || ack.revision !== revision + 1)
    return false;
  // Accept the submitted snapshot only. Later edits remain dirty.
  saved = saved.map((row, i) => [row[0], pending.periods[i][0], pending.periods[i][1], row[3]]);
  pending = null;
  revision = ack.revision;
  // Replacing a captured element mid-gesture loses moves outside its row.
  if (drag) {
    el('chart')
      .querySelectorAll('[data-index]')
      .forEach((line) => {
        line.querySelector('.name').classList.toggle('edited', dirty(Number(line.dataset.index)));
      });
    sync();
  } else {
    render();
  }
  if (!changed()) info('Сохранено в 1С · версия ' + revision);
  return true;
};
el('undo').onclick = () => {
  tasks = clone(saved);
  render();
};
el('reset').onclick = () => {
  tasks = clone(initial);
  if (!connected) saved = clone(initial);
  selected = 2;
  onlyLate = false;
  render();
};
render();
