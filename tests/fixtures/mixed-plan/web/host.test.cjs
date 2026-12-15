const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const host = fs.readFileSync(require.resolve('./host.js'), 'utf8');
function fixture() {
  const initial = [['Задача', 7, 3, 0]];
  const buttons = { save: {}, undo: {}, reset: {} };
  const c = {
    initial,
    saved: initial,
    tasks: initial,
    day0: 7,
    N: 14,
    clone: (v) => v.map((r) => r.slice()),
    window: {},
    drag: null,
    el: (id) => buttons[id],
    sync() {},
    render() {},
    info() {},
    changed: () => JSON.stringify(c.tasks) !== JSON.stringify(c.saved),
  };
  vm.runInNewContext(host, c);
  return { c, api: c.window, save: buttons.save.onclick };
}
test('rejects invalid input and a second open with dirty edits', () => {
  const { api, c } = fixture();
  for (const periods of [[], [[6, 2]], [[7, 0]], [[20, 2]], [[8.5, 2]], [[7, '3']]]) {
    assert.equal(api.itlPlanOpen(JSON.stringify({ protocol: 1, revision: 1, periods })), false);
  }
  const message = JSON.stringify({ protocol: 1, revision: 4, periods: [[9, 2]] });
  assert.equal(api.itlPlanOpen(message), true);
  c.tasks[0][1] = 10;
  assert.equal(api.itlPlanOpen(message), false);
  assert.equal(c.tasks[0][1], 10);
});
test('acknowledgement binds the exact pending revision and preserves later edits', () => {
  const { api, c, save } = fixture();
  assert.equal(api.itlPlanOpen(JSON.stringify({ protocol: 1, revision: 3, periods: null })), true);
  c.tasks[0][1] = 10;
  save();
  c.tasks[0][1] = 11;
  save();
  const request = JSON.parse(api.itlPlanTake());
  assert.deepEqual(request.periods, [[10, 3]]);
  for (const [id, rev, ok] of [
    [2, 4, false],
    [1, 3, false],
    [1, 4, true],
    [1, 4, false],
  ]) {
    assert.equal(api.itlPlanAck(JSON.stringify({ protocol: 1, request: id, revision: rev })), ok);
  }
  assert.equal(api.itlPlanTake(), '');
  assert.equal(c.saved[0][1], 10);
  assert.equal(c.tasks[0][1], 11);
});
