const el = (id) => document.getElementById(id),
  day0 = 7,
  N = 14,
  today = 14;
const initial = [
  ['Согласование требований', 7, 2, 1],
  ['Интерактивный макет', 8, 3, 1],
  ['Подготовка API', 9, 4, 0],
  ['Загрузка исходных данных', 11, 3, 0],
  ['Сборка интерфейса', 11, 5, 0],
  ['Проверка обмена', 14, 4, 0],
  ['Испытания на стенде', 16, 4, 0],
  ['Приёмка результата', 19, 2, 0],
];
function clone(rows) {
  return rows.map((r) => r.slice());
}
let saved = clone(initial),
  tasks = clone(saved),
  selected = 2,
  onlyLate = false,
  drag = null;
const overdue = (r) => !r[3] && r[1] + r[2] - 1 < today,
  dirty = (i) => tasks[i][1] !== saved[i][1] || tasks[i][2] !== saved[i][2],
  date = (n) => String(n).padStart(2, '0');
function changed() {
  return tasks.filter((_, i) => dirty(i)).length;
}
function range(r) {
  return date(r[1]) + '–' + date(r[1] + r[2] - 1);
}
function info(txt, error = false) {
  el('msg').textContent = txt;
  el('msg').className = error ? 'error' : '';
}
function place(line, i) {
  const bar = line.querySelector('.bar'),
    r = tasks[i],
    d = line.querySelector('.date');
  bar.style.left = 'calc(var(--names) + var(--dates) + var(--cell) * ' + (r[1] - day0) + ' + 3px)';
  bar.style.width = 'calc(var(--cell) * ' + r[2] + ' - 6px)';
  bar.className = 'bar ' + (r[3] ? 'done' : overdue(r) ? 'overdue' : '');
  bar.querySelector('span').textContent = r[2] + ' д';
  d.textContent = range(r);
  bar.setAttribute(
    'aria-label',
    r[0] + ' ' + range(r) + ' декабря, ' + (r[3] ? 'готово' : overdue(r) ? 'просрочено' : 'в работе'),
  );
  line.querySelector('.name').classList.toggle('edited', dirty(i));
  d.className = 'date ' + (overdue(r) ? 'late' : r[3] ? 'green' : '');
}
function sync() {
  const n = changed(),
    r = tasks[selected];
  el('save').disabled = !n || !!pending;
  el('undo').disabled = !n || !!pending;
  el('reset').disabled = !!pending;
  el('save').textContent = 'Сохранить' + (n ? ' (' + n + ')' : '');
  el('late').textContent = 'Только просроченные (' + tasks.filter(overdue).length + ')';
  el('chosen').textContent = r ? r[0] : 'Нет просроченных задач';
  ['start', 'duration'].forEach((id) => (el(id).disabled = !r));
  el('form').querySelector('[type=submit]').disabled = !r;
  el('start').value = r ? '2026-12-' + date(r[1]) : '';
  el('duration').value = r ? r[2] : '';
  info(pending ? 'Ожидается ответ 1С' : n ? 'Изменено задач: ' + n : 'Даты указаны в календарных днях');
}
function render() {
  const chart = el('chart');
  chart.textContent = '';
  let visible = tasks.map((_, i) => i).filter((i) => !onlyLate || overdue(tasks[i]));
  if (!visible.includes(selected)) selected = visible.length ? visible[0] : -1;
  function row(i) {
    const head = i === -1;
    let line = document.createElement('div');
    line.className = 'line ' + (head ? 'head' : selected === i ? 'sel' : '');
    line.innerHTML =
      '<div class="name">' +
      (head ? 'Задача' : '<span class="num">' + date(i + 1) + '</span>' + tasks[i][0]) +
      '</div><div class="date">' +
      (head ? 'Декабрь' : '') +
      '</div>';
    for (let k = 0; k < N; k++) {
      const day = document.createElement('div');
      day.className = 'day' + (k % 7 > 4 ? ' weekend' : '') + (k + day0 === today ? ' today' : '');
      if (head)
        day.innerHTML = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'][k % 7] + '<b>' + (day0 + k) + '</b>';
      line.append(day);
    }
    if (!head) {
      const bar = document.createElement('div');
      bar.className = 'bar';
      bar.tabIndex = 0;
      bar.setAttribute('role', 'button');
      bar.innerHTML = '<span></span><i title="Изменить длительность"></i>';
      line.append(bar);
      line.dataset.index = i;
      line.onclick = (e) => {
        if (!e.target.closest('.bar')) {
          selected = i;
          render();
        }
      };
      bar.onfocus = () => {
        selected = i;
        chart
          .querySelectorAll('[data-index]')
          .forEach((x) => x.classList.toggle('sel', +x.dataset.index === i));
        sync();
      };
      bar.onpointerdown = (e) => {
        if (e.button !== 0 || drag) return;
        e.preventDefault();
        bar.focus();
        bar.setPointerCapture(e.pointerId);
        drag = {
          id: e.pointerId,
          x: e.clientX,
          resize: e.target.tagName === 'I',
          width: line.querySelector('.day').getBoundingClientRect().width,
          base: tasks[i].slice(),
        };
      };
      bar.onpointermove = (e) => {
        if (!drag || drag.id !== e.pointerId) return;
        const delta = Math.round((e.clientX - drag.x) / drag.width),
          r = tasks[i],
          v = drag.base;
        if (drag.resize) r[2] = Math.max(1, Math.min(21 - r[1], v[2] + delta));
        else r[1] = Math.max(7, Math.min(21 - r[2], v[1] + delta));
        place(line, i);
        sync();
      };
      bar.onpointerup =
        bar.onpointercancel =
        bar.onlostpointercapture =
          (e) => {
            if (!drag || drag.id !== e.pointerId) return;
            if (e.type !== 'pointerup') tasks[i] = drag.base;
            drag = null;
            place(line, i);
            sync();
            if (onlyLate && !overdue(tasks[i])) render();
          };
      bar.onkeydown = (e) => {
        if (e.key === ' ' || e.key === 'Enter') {
          e.preventDefault();
          el('start').focus();
          return;
        }
        if (!['ArrowLeft', 'ArrowRight'].includes(e.key)) return;
        e.preventDefault();
        const delta = e.key === 'ArrowRight' ? 1 : -1,
          r = tasks[i];
        apply(i, r[1] + (e.shiftKey ? 0 : delta), r[2] + (e.shiftKey ? delta : 0), true);
      };
      place(line, i);
    }
    chart.append(line);
  }
  row(-1);
  visible.forEach(row);
  el('late').classList.toggle('active', onlyLate);
  el('all').classList.toggle('active', !onlyLate);
  sync();
}
function apply(i, s, d, focus) {
  if (!Number.isInteger(s) || !Number.isInteger(d) || s < 7 || d < 1 || s + d > 21) {
    info('Выберите период в пределах 7–20 декабря.', true);
    return;
  }
  tasks[i][1] = s;
  tasks[i][2] = d;
  render();
  const item = document.querySelector('[data-index="' + i + '"] .bar');
  if (focus && item) item.focus();
}
el('form').onsubmit = (e) => {
  e.preventDefault();
  if (selected >= 0) apply(selected, Number(el('start').value.slice(-2)), +el('duration').value);
};
el('all').onclick = () => {
  onlyLate = false;
  render();
};
el('late').onclick = () => {
  onlyLate = true;
  render();
};
