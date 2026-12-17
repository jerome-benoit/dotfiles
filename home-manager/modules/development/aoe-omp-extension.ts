import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent/extensibility/extensions";
import { getEnabledPlugins, resolvePluginExtensionPaths } from "@oh-my-pi/pi-coding-agent/extensibility/plugins/loader";

const companionPackage = "@agent-of-empires/omp-integration";

export default function (pi: ExtensionAPI): void {
  pi.on("session_start", async (_event, ctx) => {
    // OMP supplies agent identity to handlers, not to the extension factory.
    if (ctx.agent.kind !== "main") return;

    const manual = (await getEnabledPlugins(ctx.cwd)).find(plugin => plugin.name === companionPackage);
    if (manual) {
      if (!Bun.semver.satisfies(manual.version, ">=0.7.0") || resolvePluginExtensionPaths(manual).length === 0) {
        console.warn(
          `AoE OMP: ${companionPackage}@${manual.version} takes precedence but cannot provide launch identity. ` +
          "Install version 0.7.0 or later with an OMP extension entry, or remove the manual plugin to use the managed companion.",
        );
      }
      return;
    }

    // Load the managed plugin only when this session did not select a manual one.
    const { default: attachCompanion } = await import("./companion.ts");
    // OMP dispatches session_start over the live handler list, including the handler added here.
    attachCompanion(pi);
  });
}
