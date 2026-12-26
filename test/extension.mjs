import assert from 'node:assert/strict';
import extension from '../omp/index.ts';

const notifications = [];
const ctx = { ui: { notify: (...args) => notifications.push(args) } };
const field = () => ({ optional() { return this; } });
let start, memory, invoke;
const api = {
  zod: { string: field, number: field, array: field, object: field },
  on(event, handler) { if (event === 'session_start') start = handler; },
  registerCommand() {},
  registerTool(tool) { memory = tool; },
  exec(...args) { return invoke(...args); },
};
extension(api);
for (const [code, stdout] of [[0, '{"format":1,"messages":[]}'], [1, '{"format":1,"messages":[{"text":"review"}]}'], [1, 'bad'], [70, '']]) {
  invoke = async () => ({ code, stdout });
  await start({reason: 'startup'}, ctx);
}
let command;
invoke = async (_, args) => { command = args; return {code: 0, stdout: '{}'}; };
await memory.execute('id', {op: 'undo_finish', date: '2026-01-01'}, new AbortController().signal, undefined, ctx);
assert.equal(command[1], 'undo-finish');
console.log(JSON.stringify(notifications));
