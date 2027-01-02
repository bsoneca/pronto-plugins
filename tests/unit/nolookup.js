// Preloaded into every scratch runner of harness.js declaredRunOutput, for the runner's own http requests (a flag server's answer, an http step's):
// playwright's request context hands node:http a `lookup` option, which CI's deno (2.5.0) does not implement ("Not implemented:
// ClientRequest.options.lookup"). Dropping it leaves the request as it was, to an address that needs no lookup.
import http from "node:http";
import https from "node:https";
for (const m of [http, https]) {
  const real = m.request;
  m.request = function (...a) {
    for (const o of a) if (o && typeof o === "object" && !(o instanceof URL) && "lookup" in o) delete o.lookup;
    return real.apply(this, a);
  };
}
