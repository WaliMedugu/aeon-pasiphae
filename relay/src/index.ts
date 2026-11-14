import { OAuthProvider } from "@cloudflare/workers-oauth-provider";
import type { Env } from "./env";
import { handlePhoneRoutes, makeOAuthOptions } from "./oauth";

export { PhoneHub } from "./hub";

// OAuth binds tokens to this relay's exact public URL (the MCP "resource"), which
// is only known once a request arrives: workers.dev, a custom domain, or localhost.
const providers = new Map<string, OAuthProvider<Env>>();

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const phone = await handlePhoneRoutes(request, env, ctx);
    if (phone) return phone;
    const origin = new URL(request.url).origin;
    let provider = providers.get(origin);
    if (!provider) {
      provider = new OAuthProvider(makeOAuthOptions(origin));
      providers.set(origin, provider);
    }
    return provider.fetch(request, env, ctx);
  },
} satisfies ExportedHandler<Env>;
