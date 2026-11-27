import { realpath } from 'node:fs/promises';
import { join, sep } from 'node:path';
import type { Context } from '@deepseek-ai/cordis';
import type { ProfileContext } from '@deepseek-ai/dsh-app-boot';
import type {} from '@deepseek-ai/dsh-agent';
import type {} from '@deepseek-ai/dsh-api-session-controller';
import type {} from '@deepseek-ai/dsh-tools';

type GatedAgent = {
  id: string;
  ctx: {
    tools: { restrict(filter: { deny: string[] }): () => void };
    effect(callback: () => () => void, label: string): unknown;
  };
};

const WORKBENCH_TOOLS = new Set([
  'workbench_read_creation_request',
  'workbench_propose_requirements',
  'workbench_read_development_context',
  'workbench_verify_native_installation',
]);

export function mountWorkbenchToolGate(ctx: Context): void {
  const profile = ctx.get('profileContext') as ProfileContext;
  const disposers = new WeakMap<GatedAgent, () => void>();

  const isWorkbenchWorkspace = async (agent: GatedAgent): Promise<boolean> => {
    try {
      const inspected = await ctx.sessionController.inspect(agent.id as never);
      const cwd = inspected.meta.cwd;
      if (!cwd) return false;
      const root = await realpath(join(profile.dir, 'workdsh-workbench-sources'));
      const actual = await realpath(cwd);
      return actual === root || actual.startsWith(root + sep);
    } catch {
      return false;
    }
  };

  const apply = async (agent: GatedAgent): Promise<void> => {
    if (await isWorkbenchWorkspace(agent)) {
      disposers.get(agent)?.();
      disposers.delete(agent);
      return;
    }
    const names = ctx.tools.schemas(agent as never)
      .map(tool => tool.name)
      .filter(name => WORKBENCH_TOOLS.has(name));
    if (names.length === 0) return;
    disposers.get(agent)?.();
    const disposer = agent.ctx.tools.restrict({ deny: names });
    disposers.set(agent, disposer);
    agent.ctx.effect(() => () => {
      disposer();
      disposers.delete(agent);
    }, 'workdshWorkbenchTools.agentDispose');
  };

  const applyAll = (): Promise<void> => Promise.all((ctx.agents.list() as unknown as GatedAgent[]).map(apply))
    .then(() => undefined)
    .catch(error => {
      ctx.logger.warn(`workdsh-workbenches: tool gate failed: ${String(error)}`);
    });

  ctx.on('agent/created', ({ agent }) => {
    void apply(agent as unknown as GatedAgent).catch(error => {
      ctx.logger.warn(`workdsh-workbenches: tool gate failed: ${String(error)}`);
    });
    return undefined;
  });
  ctx.on('tools/change', () => {
    void applyAll();
    return undefined;
  });
  void applyAll();
}
