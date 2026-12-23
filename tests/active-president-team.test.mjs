import test from "node:test";
import assert from "node:assert/strict";

const key = "fz-active-president-team";
function storage(initial = {}) {
  const values = new Map(Object.entries(initial));
  return {getItem: k => values.get(k) ?? null, setItem: (k, v) => values.set(k, String(v)), removeItem: k => values.delete(k)};
}
let serial = 0;
async function loadTab(shared, session = storage()) {
  globalThis.window = {localStorage: shared, sessionStorage: session};
  return import(`../lib/active-president-team.ts?tab=${++serial}`);
}

test("Sport survives player navigation, reload, new tabs and back to old chooser", async () => {
  const shared = storage();
  const sport = 1, river = 2, clubs = [sport, river];
  let tab = await loadTab(shared);
  assert.equal(tab.activeTeamRedirect("/players", clubs, tab.readActiveTeamId()), "/choose-team");
  tab.setActiveTeamId(sport);
  for (const path of ["/dashboard", "/players", "/players/145", "/players", "/financeiro"]) {
    assert.equal(tab.activeTeamRedirect(path, clubs, tab.readActiveTeamId()), null);
    assert.equal(tab.readActiveTeamId(), sport);
  }
  assert.equal(tab.activeTeamRedirect("/choose-team", clubs, sport), "/dashboard");
  tab = await loadTab(shared);
  assert.equal(tab.readActiveTeamId(), sport);
  assert.equal(tab.activeTeamRedirect("/players/145", clubs, tab.readActiveTeamId()), null);
});

test("explicit exit and switching to River Plate invalidates stale Sport tab", async () => {
  const shared = storage();
  const sport = 1, river = 2;
  const oldTab = await loadTab(shared);
  oldTab.setActiveTeamId(sport);
  const switchingTab = await loadTab(shared);
  assert.equal(switchingTab.readActiveTeamId(), sport);
  switchingTab.leaveActiveTeam();
  assert.equal(oldTab.readActiveTeamId(), sport);
  assert.equal(oldTab.hasActiveTeamChanged(), true);
  const chooser = await loadTab(shared);
  assert.equal(chooser.readActiveTeamId(), null);
  assert.equal(chooser.activeTeamRedirect("/choose-team", [sport, river], null), null);
  chooser.setActiveTeamId(river);
  const reload = await loadTab(shared);
  assert.equal(reload.readActiveTeamId(), river);
  assert.equal(oldTab.hasActiveTeamChanged(), true);
  assert.equal(reload.activeTeamRedirect("/players/145", [sport, river], river), null);
});

test("migration preserves validated legacy choice, logout prevents resurrection", async () => {
  const shared = storage();
  const legacy = storage({[key]: "17"});
  const tab = await loadTab(shared, legacy);
  assert.equal(tab.readActiveTeamId(), 17);
  tab.setActiveTeamId(17);
  assert.equal(shared.getItem(key), "17");
  assert.equal(legacy.getItem(key), null);
  tab.setActiveTeamId(null);
  const stale = await loadTab(shared, storage({[key]: "17"}));
  assert.equal(stale.readActiveTeamId(), null);
});

test("unassigned club requires explicit selection; admin and single-club paths remain unchanged", async () => {
  const tab = await loadTab(storage());
  assert.equal(tab.activeTeamRedirect("/players", [1, 2], 9), "/choose-team");
  assert.equal(tab.activeTeamRedirect("/admin/teams", [1, 2], null), null);
  assert.equal(tab.activeTeamRedirect("/players", [1], 1), null);
  assert.equal(tab.activeTeamRedirect("/admin", [], null), null);
});
