// Development-only exporter. The compiled macOS application does not use Node.js.
import fs from 'node:fs/promises';
import { GLOBAL_RULES, PROJECT_RULES, NEVER_DESCEND, NEVER_DESCEND_NAMES, NEVER_DESCEND_SUFFIX, SKIPPED_BY_POLICY } from '../server/rules.mjs';
import { HOME, TMP } from '../server/fsutil.mjs';
const portable = s => s.replaceAll(TMP, '__DC_TMP__').replaceAll(HOME, '__DC_HOME__');
async function rule(r) {
  const { category, impact, official, ...rest } = r;
  const ctx = { projectHas: async names => names.includes('pnpm-lock.yaml') };
  const noLock = { projectHas: async () => false };
  return {
    ...rest,
    category: typeof category === 'function' ? await category(noLock) : category,
    impact: typeof impact === 'function' ? await impact(noLock) : impact,
    ...(typeof category === 'function' ? { lockedCategory: await category(ctx), lockedImpact: await impact(ctx) } : {}),
    ...(official ? { official: { ...official, cmd: official.cmd('__DC_PATH__') } } : {})
  };
}
const data = { global: await Promise.all(GLOBAL_RULES.map(rule)), project: await Promise.all(PROJECT_RULES.map(rule)), neverDescend: NEVER_DESCEND, neverNames: [...NEVER_DESCEND_NAMES], neverSuffix: NEVER_DESCEND_SUFFIX, skipped: SKIPPED_BY_POLICY };
await fs.writeFile(new URL('../native/Sources/DeepCleanCore/Resources/rules.json', import.meta.url), portable(JSON.stringify(data, null, 2)) + '\n');
console.log(`Exported ${data.global.length} global + ${data.project.length} project rules`);
