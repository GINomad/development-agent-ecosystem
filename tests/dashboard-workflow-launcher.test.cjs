const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');

test('choosing an assigned task reveals its optional history fields and focuses the selected task', async () => {
  const source = fs.readFileSync(path.join(__dirname, '../dashboard/app.js'), 'utf8');
  const start = source.indexOf("document.querySelector('#loadTasks').addEventListener");
  const end = source.indexOf("document.querySelector('#saveReviewerNote')", start);
  const element = () => ({
    children: [], value: '', open: false, focused: false,
    append(...children) { this.children.push(...children); },
    replaceChildren() { this.children = []; },
    addEventListener(type, handler) { this[type] = handler; },
    focus() { this.focused = true; }
  });
  const elements = Object.fromEntries(['#loadTasks', '#taskInbox', '#taskSelector', '#taskId', '#workflowOptions', '[data-mode="manual"]'].map(id => [id, element()]));
  let manualSelected = false;
  elements['[data-mode="manual"]'].click = () => { manualSelected = true; };
  const item = {id: 42, title: 'Example task', url: 'https://example.test/tasks/42', type: 'Task', state: 'Active'};
  const context = vm.createContext({
    document: {querySelector: id => elements[id], createElement: element},
    api: async () => ({workItems: [item]}), log() {}, selectedInboxTask: null
  });
  vm.runInContext(source.slice(start, end), context);
  await elements['#loadTasks'].click();
  elements['#taskInbox'].children[0].click();
  assert.equal(manualSelected, true);
  assert.equal(elements['#workflowOptions'].open, true);
  assert.equal(elements['#taskSelector'].focused, true);
  assert.equal(elements['#taskSelector'].value, item.url);
  assert.equal(elements['#taskId'].value, 'task-42');
  assert.equal(context.selectedInboxTask, item);
});
