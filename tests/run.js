// Headless test runner for CheapBids: loads the real addon under a mocked WoW API
// (Lua via fengari) and runs the spec. Usage: node tests/run.js
//
// Two SEPARATE Lua states:
//   1) legacy (TBC Anniversary): mocks.lua -> CheapBids.lua -> spec.lua (+ plug-in specs)
//   2) modern (WoW Forever, C_AuctionHouse): mocks.lua -> mocks_modern.lua -> Modern.lua
//      -> CheapBids.lua -> spec_modern.lua
// Exit code is non-zero when either state reports TEST_FAILED > 0.
const fs = require('fs');
const path = require('path');
const fengari = require('fengari');
const { lua, lauxlib, lualib } = fengari;
const to = fengari.to_luastring;

function newState() {
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  return L;
}

function run(L, file) {
  const src = fs.readFileSync(file, 'utf8');
  if (lauxlib.luaL_loadbuffer(L, to(src), null, to('@' + path.basename(file))) !== lua.LUA_OK) {
    console.error('LOAD ERROR (' + file + '): ' + lua.lua_tojsstring(L, -1));
    process.exit(2);
  }
  if (lua.lua_pcall(L, 0, 0, 0) !== lua.LUA_OK) {
    console.error('RUNTIME ERROR (' + file + '): ' + lua.lua_tojsstring(L, -1));
    process.exit(2);
  }
}

function failedCount(L) {
  lua.lua_getglobal(L, to('TEST_FAILED'));
  const n = lua.lua_tointeger(L, -1);
  lua.lua_pop(L, 1);
  return n;
}

// ---- 0) every literal format string must be a valid Lua 5.1 format ----
// A bare "%" (like "5% cut") only fails when that line runs in game.
function badFormats() {
  const spec = /%(?:%|[-+#0]*\d*(?:\.\d+)?[cdiouxXeEfgGqs])/g;
  const literal = /^\s*(?:"((?:[^"\\\n]|\\.)*)"|'((?:[^'\\\n]|\\.)*)')/;
  const root = path.join(__dirname, '..');
  let bad = 0, checked = 0;
  for (const dir of fs.readdirSync(root).filter((d) => d.startsWith('CheapBids'))) {
    for (const name of fs.readdirSync(path.join(root, dir)).filter((f) => f.endsWith('.lua'))) {
      const src = fs.readFileSync(path.join(root, dir, name), 'utf8');
      for (const call of src.matchAll(/\bformat\s*\(/g)) {
        let rest = src.slice(call.index + call[0].length);
        let text = '';
        for (let m = literal.exec(rest); m; m = literal.exec(rest)) {   // "a" .. "b"
          text += m[1] ?? m[2];
          rest = rest.slice(m[0].length);
          const concat = /^\s*\.\./.exec(rest);
          if (!concat) break;
          rest = rest.slice(concat[0].length);
        }
        if (!text) continue;
        checked++;
        if (text.replace(spec, '').includes('%')) {
          bad++;
          const line = src.slice(0, call.index).split('\n').length;
          console.log(`  FAIL: bad format string ${dir}/${name}:${line}: ${text}`);
        }
      }
    }
  }
  console.log(`RESULT (format strings): ${checked} checked, ${bad} bad`);
  return bad;
}
const formatsFailed = badFormats();

// ---- 1) legacy client ----
const L = newState();
run(L, path.join(__dirname, 'mocks.lua'));
run(L, path.join(__dirname, '..', 'CheapBids', 'CheapBids.lua'));
run(L, path.join(__dirname, 'spec.lua'));
run(L, path.join(__dirname, '..', 'CheapBids_Disenchant', 'Disenchant.lua'));
run(L, path.join(__dirname, 'spec_disenchant.lua'));
run(L, path.join(__dirname, '..', 'CheapBids_Prospect', 'Prospect.lua'));
run(L, path.join(__dirname, 'spec_prospect.lua'));
const legacyFailed = failedCount(L);

// ---- 2) modern client (C_AuctionHouse), fresh state ----
const M = newState();
run(M, path.join(__dirname, 'mocks.lua'));
run(M, path.join(__dirname, 'mocks_modern.lua'));
run(M, path.join(__dirname, '..', 'CheapBids', 'Modern.lua'));
run(M, path.join(__dirname, '..', 'CheapBids', 'CheapBids.lua'));
run(M, path.join(__dirname, 'spec_modern.lua'));
const modernFailed = failedCount(M);

// ---- 3) the Hunt tab (WoW Forever), fresh state, files in the _Camelot.toc order ----
const H = newState();
run(H, path.join(__dirname, 'mocks.lua'));
run(H, path.join(__dirname, 'mocks_modern.lua'));
run(H, path.join(__dirname, '..', 'CheapBids', 'Modern.lua'));
run(H, path.join(__dirname, '..', 'CheapBids', 'CheapBids.lua'));
run(H, path.join(__dirname, '..', 'CheapBids', 'Hunt.lua'));
run(H, path.join(__dirname, 'spec_hunt.lua'));
const huntFailed = failedCount(H);

process.exit(formatsFailed > 0 || legacyFailed > 0 || modernFailed > 0 || huntFailed > 0 ? 1 : 0);
