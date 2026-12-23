import assert from 'node:assert/strict';
import { tryAcquirePresidentTab } from '../lib/president-tabs.ts';
const held = new Set();
const locks = { async request(name, options, callback) {
  assert.equal(options.ifAvailable,true);
  if(held.has(name)) return callback(null);
  held.add(name);
  try { return await callback({name}); } finally { held.delete(name); }
}};
const tabs=await Promise.all(Array.from({length:6},()=>tryAcquirePresidentTab("president-a",locks)));
assert.equal(tabs.filter(Boolean).length,3);
assert.equal(tabs.filter(x=>x===null).length,3);
const other=await tryAcquirePresidentTab("president-b",locks); assert.ok(other);
tabs.find(Boolean)(); await new Promise(r=>setImmediate(r));
const reopened=await tryAcquirePresidentTab("president-a",locks); assert.ok(reopened);
assert.equal(await tryAcquirePresidentTab("president-a",locks),null);
for(const lease of tabs) lease?.(); other(); reopened(); await new Promise(r=>setImmediate(r));
assert.equal(held.size,0);
console.log("PASS: 3 simultaneous tabs, 4th blocked, per-account separation, release and reopen.");
