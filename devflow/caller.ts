// Which directory board.ts reads a flow from when none is named: bin/pronto-devflow runs it from its own checkout, so it
// hands the caller's directory over as PRONTO_DEVFLOW_CWD (empty counts as unset); run directly, it is the current one.
import { resolve } from "node:path";

export const callerDirOf = (env: string | undefined, cwd: string): string => env || cwd;

/** The repository `why <KEY> [<repo>]` names: a relative path is the caller's, not the checkout's; none is the caller's directory. */
export const repoDirOf = (arg: string | undefined, caller: string): string => (arg ? resolve(caller, arg) : caller);
