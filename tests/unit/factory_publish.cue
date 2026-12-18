// The factory's publish step (factory/publish.js) and Actor 2's step timeouts and env (factory/substrate.js), with the Actor 1 brief.
// All keys, shas, repos and tokens are invented placeholders.
package unit

_pubSha:   "0123456789abcdef0123456789abcdef01234567"
_pubOther: "89abcdef0123456789abcdef0123456789abcdef"
_pubLast:  "fedcba9876543210fedcba9876543210fedcba98"
_pubBranch: "pp-12/add-thing"
_pubToken: "sk-ant-oat01-fakeTestToken1234567890"
_pubBase: {branch: *_pubBranch | _, key: "PP-12", verifiedHead: _pubSha, actor2Head: *_pubSha | _, remoteHead: *null | _, lastPushedHead: *null | _, existingPr: null, noPublish: *false | _}
_pubTargets: {admittedTargets: [
	{path: "apps/brawl-chess", admitted: true, verbs: ["./saytw generate", "UNIT_ALL=1 ./saytw test"], timeoutSec: 2400, env: {GOMEMLIMIT: "3000MiB"}},
	{path: "tools/machine", admitted: true, verbs: ["cue vet -c ."]},
]}

cases: {
	"factory publish: planPublish creates when origin has no branch, with an empty lease so a race fails the push": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase], holds: {action: "create", push: true, lease: "refs/heads/\(_pubBranch):"}},
	]}
	"factory publish: planPublish updates only a branch whose head the factory pushed, leased on that head": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {remoteHead: _pubLast, lastPushedHead: _pubLast}], holds: {action: "update", push: true, lease: "refs/heads/\(_pubBranch):\(_pubLast)"}},
	]}
	"factory publish: planPublish pushes nothing when origin already has the verified head": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {remoteHead: _pubSha}], holds: {action: "noop", push: false, lease: null}},
	]}
	"factory publish: planPublish refuses a branch origin has at a head the factory never pushed": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {remoteHead: _pubOther}], holds: {action: "refuse", push: false}},
		{call: "factoryrun.planPublish", args: [_pubBase & {remoteHead: _pubOther}]},
		{get: "reason", matches: "not pushed by the factory"},
		{call: "factoryrun.planPublish", args: [_pubBase & {remoteHead: _pubOther, lastPushedHead: _pubLast}], holds: {action: "refuse"}, why: "a recorded push that is not origin's head is someone else's commit"},
	]}
	"factory publish: planPublish refuses main and another key's branch": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {branch: "main"}], holds: {action: "refuse", push: false}},
		{call: "factoryrun.planPublish", args: [_pubBase & {branch: "pp-99/other"}], holds: {action: "refuse", push: false}},
		{call: "factoryrun.planPublish", args: [_pubBase & {branch: "pp-12"}], holds: {action: "refuse"}, why: "the branch is <key>/…, not the bare key"},
	]}
	"factory publish: planPublish refuses a head Actor 2 did not verify": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {actor2Head: _pubOther}], holds: {action: "refuse", push: false}},
		{call: "factoryrun.planPublish", args: [_pubBase & {actor2Head: null}], holds: {action: "refuse"}},
	]}
	"factory publish: planPublish skips with --no-publish, whatever origin holds": {suite: "factory", steps: [
		{call: "factoryrun.planPublish", args: [_pubBase & {noPublish: true}], holds: {action: "skip", push: false}},
		{call: "factoryrun.planPublish", args: [_pubBase & {noPublish: true, remoteHead: _pubOther}], holds: {action: "skip"}},
	]}
	"factory publish: pushArgs holds one --force-with-lease and never --force, a + refspec, --mirror or main": {suite: "factory", steps: [
		{call: "factoryrun.publishArgsAudit", args: [_pubBranch, "refs/heads/\(_pubBranch):"], holds: {bareForce: false, plusRefspec: false, mirror: false, toMain: false, leaseCount: 1, leaseArg: "--force-with-lease=refs/heads/\(_pubBranch):", refspecs: ["refs/heads/\(_pubBranch):refs/heads/\(_pubBranch)"]}},
		{call: "factoryrun.publishArgsAudit", args: [_pubBranch, "refs/heads/\(_pubBranch):\(_pubLast)"], holds: {bareForce: false, plusRefspec: false, toMain: false, leaseCount: 1}},
		{call: "factoryrun.pushArgs", args: ["/x", "https://github.com/o/r.git", "main", "refs/heads/main:"], throws: "refusing to push branch main"},
		{call: "factoryrun.pushArgs", args: ["/x", "https://github.com/o/r.git", "+\(_pubBranch)", "refs/heads/+\(_pubBranch):"], throws: "refusing to push branch"},
		{call: "factoryrun.pushArgs", args: ["/x", "https://github.com/o/r.git", _pubBranch, "refs/heads/main:"], throws: "refusing a lease"},
		{call: "factoryrun.pushArgs", args: ["/x", "https://github.com/o/r.git", _pubBranch, "refs/heads/\(_pubBranch):not-a-sha"], throws: "refusing a lease"},
	]}
	"factory publish: prCreateArgs opens a DRAFT PR on main held by no-automerge, never --auto or a merge": {suite: "factory", steps: [
		{call: "factoryrun.publishArgsAudit", args: [_pubBranch, "refs/heads/\(_pubBranch):"], holds: {draft: true, auto: false, merge: false, labelPair: "no-automerge", base: "main"}},
		{call: "factoryrun.prEditArgs", args: ["o/r", 7, "/x/body.md"], expect: ["pr", "edit", "7", "-R", "o/r", "--body-file", "/x/body.md"]},
	]}
	"factory publish: the update path re-holds with disable-auto, the label and back to draft, then reads the hold back": {suite: "factory", steps: [
		{call: "factoryrun.prDisableAutoArgs", args: ["o/r", 7], expect: ["pr", "merge", "7", "-R", "o/r", "--disable-auto"]},
		{call: "factoryrun.prHoldLabelArgs", args: ["o/r", 7], expect: ["pr", "edit", "7", "-R", "o/r", "--add-label", "no-automerge"]},
		{call: "factoryrun.prUndoReadyArgs", args: ["o/r", 7], expect: ["pr", "ready", "7", "-R", "o/r", "--undo"]},
		{call: "factoryrun.prViewHeldArgs", args: ["o/r", 7], expect: ["pr", "view", "7", "-R", "o/r", "--json", "isDraft,labels,autoMergeRequest"]},
	]}
	"factory publish: planHoldSteps runs only what an open PR needs, in order": {suite: "factory", steps: [
		{call: "factoryrun.planHoldSteps", args: [{isDraft: false, labels: [], autoMergeRequest: {enabledBy: {}}}, "o/r", 7], expect: [
			["pr", "merge", "7", "-R", "o/r", "--disable-auto"],
			["pr", "edit", "7", "-R", "o/r", "--add-label", "no-automerge"],
			["pr", "ready", "7", "-R", "o/r", "--undo"],
		]},
		{call: "factoryrun.planHoldSteps", args: [{isDraft: true, labels: [{name: "no-automerge"}], autoMergeRequest: null}, "o/r", 7], expect: [], why: "already held: nothing runs"},
		{call: "factoryrun.planHoldSteps", args: [{isDraft: true, labels: [{name: "no-automerge"}], autoMergeRequest: {enabledBy: {}}}, "o/r", 7], expect: [["pr", "merge", "7", "-R", "o/r", "--disable-auto"]]},
		{call: "factoryrun.planHoldSteps", args: [{isDraft: false, labels: [{name: "no-automerge"}], autoMergeRequest: null}, "o/r", 7], expect: [["pr", "ready", "7", "-R", "o/r", "--undo"]]},
		{call: "factoryrun.planHoldSteps", args: [{isDraft: true, labels: [{name: "other"}], autoMergeRequest: null}, "o/r", 7], expect: [["pr", "edit", "7", "-R", "o/r", "--add-label", "no-automerge"]]},
		{call: "factoryrun.planHoldSteps", args: [{isDraft: true, labels: [{name: "no-automerge"}]}, "o/r", 7], expect: [], why: "a missing autoMergeRequest field is off"},
	]}
	"factory publish: verifyDeadlineMin is the gate steps' timeouts plus 10 min, raised only by the flag": {suite: "factory", steps: [
		{call: "factoryrun.verifyDeadlineMin", args: [[{timeoutMs: 600000}, {timeoutMs: 1200000}], 0], expect: 40},
		{call: "factoryrun.verifyDeadlineMin", args: [[{timeoutMs: 600000}], 5], expect: 20, why: "a flag below the sum cannot lower it"},
		{call: "factoryrun.verifyDeadlineMin", args: [[{timeoutMs: 600000}], 90], expect: 90},
		{call: "factoryrun.verifyDeadlineMin", args: [[], 0], expect: 10},
		{call: "factoryrun.verifyDeadlineMin", args: [[{timeoutMs: 86400000}, {timeoutMs: 86400000}, {timeoutMs: 86400000}, {timeoutMs: 86400000}], 0], expect: 1440, why: "the steps sum past a day: capped at runBudget.verifyMin"},
	]}
	"factory publish: checkPrHeld passes only a labelled draft with no auto-merge request": {suite: "factory", steps: [
		{call: "factoryrun.checkPrHeld", args: ["{\"isDraft\":true,\"labels\":[{\"name\":\"no-automerge\"}],\"autoMergeRequest\":null}"], expect: {held: true, reason: null}},
		{call: "factoryrun.checkPrHeld", args: ["{\"isDraft\":false,\"labels\":[{\"name\":\"no-automerge\"}],\"autoMergeRequest\":null}"], holds: {held: false}},
		{call: "factoryrun.checkPrHeld", args: ["{\"isDraft\":true,\"labels\":[],\"autoMergeRequest\":null}"], holds: {held: false}},
		{call: "factoryrun.checkPrHeld", args: ["{\"isDraft\":true,\"labels\":[{\"name\":\"no-automerge\"}],\"autoMergeRequest\":{\"enabledBy\":{}}}"], holds: {held: false}},
		{call: "factoryrun.checkPrHeld", args: ["not json"], holds: {held: false}},
		{call: "factoryrun.checkPrHeld", args: ["{\"isDraft\":false,\"labels\":[],\"autoMergeRequest\":null}"]},
		{get: "reason", matches: "^PR not held"},
	]}
	"factory publish: credentialArgs only clears the inherited helpers; gh's helper is never added": {suite: "factory", steps: [
		{call: "factoryrun.credentialArgs", args: [], expect: ["-c", "credential.helper=", "-c", "credential.https://github.com.helper="]},
		{call: "factoryrun.credentialArgs", args: [false], expect: ["-c", "credential.helper=", "-c", "credential.https://github.com.helper="], why: "a stale caller's flag changes nothing"},
	]}
	"factory publish: checkGhToken takes a fine-grained token whose admin reads are refused and whose dry-run push works": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 404], pushDryRun: {ok: true}}], holds: {ok: true, reason: null}},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 403], pushDryRun: {ok: true}}], holds: {ok: true}},
	]}
	"factory publish: checkGhToken ignores the account's role: only the token's grants decide": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", perms: {push: true, admin: true}, adminStatuses: [403, 403], pushDryRun: {ok: true}}], holds: {ok: true}, why: "GET /repos permissions is the owner's role, so an owner-made token must not be refused for it"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", perms: {push: true, admin: false}, adminStatuses: [403, 403], pushDryRun: {ok: false}}], holds: {ok: false}, why: "push:true from the account does not make a read-only token pass"},
	]}
	"factory publish: checkGhToken refuses a classic ghp_ token even with the right grants": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "ghp_abcdefgh", adminStatuses: [403, 403], pushDryRun: {ok: true}}], holds: {ok: false}},
		{get: "reason", matches: "not a fine-grained"},
		{call: "factoryrun.checkGhToken", args: [{adminStatuses: [403, 403], pushDryRun: {ok: true}}], holds: {ok: false}, why: "no prefix is no token"},
	]}
	"factory publish: checkGhToken refuses a token that reads an admin-only endpoint": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [200, 403], pushDryRun: {ok: true}}], holds: {ok: false}},
		{get: "reason", matches: "admin or secrets access"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 200], pushDryRun: {ok: true}}], holds: {ok: false}},
	]}
	"factory publish: checkGhToken refuses an admin check that did not run or could not be confirmed": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", pushDryRun: {ok: true}}], holds: {ok: false}},
		{get: "reason", matches: "not checked"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [], pushDryRun: {ok: true}}], holds: {ok: false}},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 401], pushDryRun: {ok: true}}], holds: {ok: false}},
		{get: "reason", matches: "could not be confirmed"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 0], pushDryRun: {ok: true}}], holds: {ok: false}, why: "a network failure is not a denial"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 502], pushDryRun: {ok: true}}], holds: {ok: false}},
	]}
	"factory publish: checkGhToken refuses a token whose dry-run push fails": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 404], pushDryRun: {ok: false}}], holds: {ok: false}},
		{get: "reason", matches: "cannot push"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 404], pushDryRun: null}], holds: {ok: false}},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [403, 404]}], holds: {ok: false}},
	]}
	"factory publish: adminProbePaths are the repo's admin-only reads": {suite: "factory", steps: [
		{call: "factoryrun.adminProbePaths", args: ["bsoneca", "pronto"], expect: ["/repos/bsoneca/pronto/actions/permissions", "/repos/bsoneca/pronto/actions/secrets/public-key"]},
	]}
	"factory publish: pushProbeArgs is a dry-run push of HEAD to a throwaway ref, helpers cleared, the token never in argv": {suite: "factory", steps: [
		{call: "factoryrun.pushProbeArgs", args: ["/tmp/p", "https://x-access-token@github.com/o/r.git", ["-c", "credential.helper="]], expect: ["-C", "/tmp/p", "-c", "core.hooksPath=/dev/null", "-c", "credential.helper=", "push", "--dry-run", "https://x-access-token@github.com/o/r.git", "HEAD:refs/heads/pronto-factory-token-probe"]},
	]}
	"factory publish: tokenSource reads a named file only, even an empty name; the Keychain only on a Mac with none named": {suite: "factory", steps: [
		{call: "factoryrun.tokenSource", args: [{file: "", os: "darwin"}], expect: "file", why: "an empty PRONTO_FACTORY_GH_TOKEN_FILE fails closed, never falls to the Keychain"},
		{call: "factoryrun.tokenSource", args: [{file: "/run/secrets/t", os: "darwin"}], expect: "file"},
		{call: "factoryrun.tokenSource", args: [{os: "darwin"}], expect: "keychain"},
		{call: "factoryrun.tokenSource", args: [{file: null, os: "darwin"}], expect: "keychain"},
		{call: "factoryrun.tokenSource", args: [{os: "linux"}], expect: "none"},
	]}
	"factory publish: an empty token-file name in the environment fails closed with no scoped token": {suite: "factory", steps: [
		{call: "factoryrun.publishWithEmptyEnvTokenFile", args: [], holds: {ok: false, published: false}},
		{get: "reason", matches: "^publish: no scoped token$"},
	]}
	"factory publish: publishEnvExtras gives git the askpass and its token var, gh only GH_TOKEN": {suite: "factory", steps: [
		{call: "factoryrun.publishEnvExtras", args: ["github_pat_x", "/t/askpass.sh"], holds: {git: {GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: "/t/askpass.sh", PRONTO_FACTORY_ASKPASS_TOKEN: "github_pat_x"}, gh: {GH_TOKEN: "github_pat_x"}}},
		{get: "gh", expect: {GH_TOKEN: "github_pat_x"}, why: "no askpass token var for gh"},
		{call: "factoryrun.publishEnvExtras", args: ["github_pat_x", "/t/askpass.sh"]},
		{get: "git", matches: "^(?![\\s\\S]*GH_TOKEN)", why: "no GH_TOKEN for git"},
	]}
	"factory publish: secretApplyArgs applies server-side, forcing conflicts with a client-side apply's owner, so no annotation copies the token": {suite: "factory", steps: [
		{call: "factoryrun.secretApplyArgs", args: [], expect: ["apply", "--server-side", "--force-conflicts", "--field-manager=pronto-factory", "-f", "-"]},
	]}
	"factory publish: the old last-applied-configuration annotation is cleared before the apply, a missing Secret tolerated": {suite: "factory", steps: [
		{call: "factoryrun.secretAnnotationClearArgs", args: ["github-token-o-r", "pronto-factory"], expect: ["annotate", "secret", "github-token-o-r", "-n", "pronto-factory", "kubectl.kubernetes.io/last-applied-configuration-"]},
		{call: "factoryrun.annotationClearTolerated", args: [{ok: true}], expect: true},
		{call: "factoryrun.annotationClearTolerated", args: [{ok: false, stderr: "Error from server (NotFound): secrets \"x\" not found"}], expect: true},
		{call: "factoryrun.annotationClearTolerated", args: [{ok: false, stderr: "Unable to connect to the server"}], expect: false},
	]}
	"factory publish: checkGhToken counts a 403 as denied only when it is not a rate limit": {suite: "factory", steps: [
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [{status: 403, remaining: "4999"}, {status: 404}], pushDryRun: {ok: true}}], holds: {ok: true}},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [{status: 403, remaining: "0"}, {status: 404}], pushDryRun: {ok: true}}], holds: {ok: false}},
		{get: "reason", matches: "could not be confirmed"},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [{status: 403, remaining: "10", retryAfter: "60"}, {status: 404}], pushDryRun: {ok: true}}], holds: {ok: false}},
		{call: "factoryrun.checkGhToken", args: [{prefix: "github_pat_", adminStatuses: [{status: 404, remaining: "0"}, {status: 404}], pushDryRun: {ok: true}}], holds: {ok: true}, why: "a 404 is the token's own answer"},
	]}
	"factory publish: gitEnvFrom drops the ssh agent and command and the user and system git config, keeping the askpass vars": {suite: "factory", steps: [
		{call: "factoryrun.gitEnvFrom", args: [{PATH: "/bin", HOME: "/h", SSH_AUTH_SOCK: "/s", GIT_SSH_COMMAND: "ssh -i k"}, {GIT_ASKPASS: "/a", PRONTO_FACTORY_ASKPASS_TOKEN: "t"}], expect: {PATH: "/bin", HOME: "/h", GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", GIT_ASKPASS: "/a", PRONTO_FACTORY_ASKPASS_TOKEN: "t"}},
	]}
	"factory publish: publishVerified refuses a .github/ or gate-file change, or one outside the target, before any token or network use": {suite: "factory", steps: [
		{call: "factoryrun.publishWithTokenFile", args: [null, [".github/workflows/x.yml"]], holds: {ok: false, published: false}},
		{get: "reason", matches: "^publish: refused \\.github/ change"},
		{call: "factoryrun.publishWithTokenFile", args: [null, ["apps/a/saytw"]], holds: {ok: false}},
		{get: "reason", matches: "factory gate change"},
		{call: "factoryrun.publishWithTokenFile", args: [null, []], holds: {ok: false}},
		{get: "reason", matches: "no changed files"},
		{call: "factoryrun.publishWithTokenFile", args: [null, ["apps/a/x.js"]], holds: {ok: false}},
		{get: "reason", matches: "^publish: no scoped token$", why: "a clean change gets as far as the token"},
	]}
	"factory publish: ghSecretManifest is the Secret in pronto-factory with no token in it, its name safe for Kubernetes": {suite: "factory", steps: [
		{call: "factoryrun.ghSecretManifest", args: ["bsoneca", "pronto"], holds: {apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: "github-token-bsoneca-pronto", namespace: "pronto-factory"}}},
		{call: "factoryrun.ghSecretManifest", args: ["bsoneca", "pronto"], matches: "^(?![\\s\\S]*(stringData|\"data\"|github_pat_))", why: "the token is added on stdin by provision-gh-secret, never in the manifest"},
		{call: "factoryrun.ghSecretManifest", args: ["Some_Org", "My.Repo"], holds: {metadata: {name: "github-token-some-org-my-repo"}}, why: "uppercase, underscore and dot are not name characters"},
	]}
	"factory publish: no token file fails closed with no scoped token, never falling back to gh": {suite: "factory", steps: [
		{call: "factoryrun.publishWithTokenFile", args: [null], holds: {ok: false, published: false}},
		{get: "reason", matches: "^publish: no scoped token$"},
	]}
	"factory publish: an empty or classic token file fails closed the same way": {suite: "factory", steps: [
		{call: "factoryrun.publishWithTokenFile", args: [""], holds: {ok: false, published: false}},
		{get: "reason", matches: "^publish: no scoped token$"},
		{call: "factoryrun.publishWithTokenFile", args: ["ghp_abcdefghijklmnopqrstuvwxyz0123456789"], holds: {ok: false, published: false}},
		{get: "reason", matches: "^publish: no scoped token$"},
	]}
	"factory publish: buildPrBody lists every gate step with exit and duration, the head and the hold, and redacts a token": {suite: "factory", steps: [
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", attempt: 2, base: _pubBranch, head: _pubSha, isolation: true, steps: [
			{name: "./saytw generate", code: 0, durationMs: 76500},
			{name: "UNIT_ALL=1 ./saytw test | tee \(_pubToken)", code: 0, durationMs: 287000},
			{name: "git rev-parse HEAD (= verified head)", code: 0, durationMs: 900},
		]}, [_pubToken]], matches: "^(?![\\s\\S]*sk-ant-)[\\s\\S]*$", why: "the token reaches the body through a step name; the secret list holds it"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: [{name: "./saytw lint", code: 0, durationMs: 29800}, {name: "./saytw test", code: 0, durationMs: 287000}]}], matches: "`\\./saytw lint` \\| 0 \\| 29\\.8 s"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: [{name: "./saytw lint", code: 0, durationMs: 29800}, {name: "./saytw test", code: 0, durationMs: 287000}]}], matches: "`\\./saytw test` \\| 0 \\| 287\\.0 s"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: []}], matches: _pubSha},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: []}], matches: "Held: draft \\+ `no-automerge`; mark ready only after reading the diff"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: []}], matches: "Actor 2 reported"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: []}], matches: "Actor 2 ran this branch's own code: these exits are evidence, not proof; review the diff of tests/, bayt\\.cue and \\.task/ too\\."},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: []}], matches: "^(?![\\s\\S]*Verified in)[\\s\\S]*$"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: [{name: "x", code: 0}]}, ["a-literal-secret"]], matches: "^(?![\\s\\S]*a-literal)[\\s\\S]*$"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: [{name: "echo a-literal-secret", code: 0}]}, ["a-literal-secret"]], matches: "\\[REDACTED\\]"},
		{call: "factoryrun.buildPrBody", args: [{key: "PP-12", head: _pubSha, steps: [{name: "echo a-literal-secret", code: 0}]}, ["a-literal-secret"]], matches: "^(?![\\s\\S]*a-literal)[\\s\\S]*$", why: "the secret sits in a step name, where it reaches the body"},
	]}
	"factory publish: buildPrTitle starts with the key and redacts a token": {suite: "factory", steps: [
		{call: "factoryrun.buildPrTitle", args: ["PP-12", "Add the thing"], expect: "PP-12: Add the thing"},
		{call: "factoryrun.buildPrTitle", args: ["PP-12", "Add \(_pubToken)"], expect: "PP-12: Add [REDACTED]"},
	]}
	"factory publish: parseGithubRemote reads https and ssh remotes of GitHub only": {suite: "factory", steps: [
		{call: "factoryrun.parseGithubRemote", args: ["https://github.com/bsoneca/pronto-plugins.git"], expect: "bsoneca/pronto-plugins"},
		{call: "factoryrun.parseGithubRemote", args: ["git@github.com:bsoneca/pronto.git"], expect: "bsoneca/pronto"},
		{call: "factoryrun.parseGithubRemote", args: ["https://gitlab.com/o/r.git"], expect: null},
	]}
	"factory substrate: buildProntoWorkflowCommands carries each target's timeout and env into its steps": {suite: "factory", steps: [
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"], targetConfig: _pubTargets}]},
		{get: "steps", holds: [
			{cmd: "(cd apps/brawl-chess && ./saytw generate)", timeoutMs: 2400000, env: {GOMEMLIMIT: "3000MiB"}},
			{cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", timeoutMs: 2400000, env: {GOMEMLIMIT: "3000MiB"}},
		]},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: _pubTargets}]},
		{get: "steps", holds: [{cmd: "(cd tools/machine && cue vet -c .)", timeoutMs: 600000, env: {}}], why: "no timeoutSec is 600 s, no env is empty"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"], targetConfig: _pubTargets}]},
		{get: "commands.1", expect: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", why: "commands stays for its other readers"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"], targetConfig: _pubTargets}]},
		{get: "targets", expect: ["apps/brawl-chess"], why: "the folders checkPublish allows changes in"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["bsoneca/pronto-plugins"]},
		{get: "steps.0.timeoutMs", expect: 600000},
	]}
	"factory substrate: buildProntoWorkflowCommands refuses a bad env name, a token in an env value and a bad timeout": {suite: "factory", steps: [
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: {admittedTargets: [{path: "tools/machine", admitted: true, verbs: ["x"], env: {"bad-name": "1"}}]}}], throws: "invalid env name"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: {admittedTargets: [{path: "tools/machine", admitted: true, verbs: ["x"], env: {"lower": "1"}}]}}], throws: "invalid env name"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: {admittedTargets: [{path: "tools/machine", admitted: true, verbs: ["x"], env: {A_KEY: _pubToken}}]}}], throws: "invalid env value"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: {admittedTargets: [{path: "tools/machine", admitted: true, verbs: ["x"], timeoutSec: 0}]}}], throws: "invalid timeoutSec"},
	]}
	"factory run: buildBrief tells Actor 1 to run generate, stage what it wrote, then lint and test in the app": {suite: "factory", steps: [
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "Add the thing"}], matches: "\\./saytw generate.*git add.*\\./saytw lint.*\\./saytw test"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "Add the thing"}, "", [
			{cmd: "(cd apps/brawl-chess && ./saytw generate)", env: {GOMEMLIMIT: "3000MiB"}},
			{cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", env: {GOMEMLIMIT: "3000MiB"}},
		]], matches: "- `export GOMEMLIMIT=3000MiB; \\(cd apps/brawl-chess && \\./saytw test\\)`", why: "Claude's list runs the plain test"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "Add the thing"}, "", [{cmd: "(cd tools/machine && cue vet -c .)", env: {}}]], matches: "- `\\(cd tools/machine && cue vet -c \\.\\)`"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "Add the thing"}, "", [{cmd: "x", env: {}}]], matches: "^(?![\\s\\S]*\\./saytw lint)[\\s\\S]*$", why: "with the real verbs the hand-written ones are gone"},
	]}
	"factory run: buildBrief has Claude run the plain test; the verifier runs the full gate (PRONTO-3628)": {suite: "factory", steps: [
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "(cd apps/brawl-chess && ./saytw generate)", env: {GOMEMLIMIT: "3000MiB"}}, {cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", env: {GOMEMLIMIT: "3000MiB"}}]], matches: "run these[^\\n]*\\n- `export GOMEMLIMIT=3000MiB; \\(cd apps/brawl-chess && \\./saytw generate\\)`\\n- `export GOMEMLIMIT=3000MiB; \\(cd apps/brawl-chess && \\./saytw test\\)`\\n\\n.*\\n\\nNever set UNIT_ALL or pass --all[\\s\\S]*For the bar only[^\\n]*\\n- [^\\n]*generate[^\\n]*\\n- `export GOMEMLIMIT=3000MiB; \\(cd apps/brawl-chess && UNIT_ALL=1 \\./saytw test\\)`", why: "Claude's list has the plain test line, the warning names the switch, the bar keeps the real step"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "deno test x.ts -- factory --all", env: {}}]], matches: "run these[^\\n]*\\n- `deno test x\\.ts -- factory`\\n[\\s\\S]*For the bar only[^\\n]*\\n- `deno test x\\.ts -- factory --all`", why: "a trailing --all is taken off"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "export UNIT_ALL=1; ./saytw test", env: {}}]], matches: "run these[^\\n]*\\n- `\\./saytw test`\\n[\\s\\S]*- `export UNIT_ALL=1; \\./saytw test`", why: "the export form leaves the bare command, not `export cmd`"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "(cd tools/factory && UNIT_ALL=1 deno test --no-config tests/unit.ts -- target)", env: {}}]], matches: "run these[^\\n]*\\n- `\\(cd tools/factory && deno test --no-config tests/unit\\.ts -- target\\)`\\n", why: "the deno test form"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "./saytw lint", env: {}}, {cmd: "./saytw test", env: {}}]], matches: "^(?![\\s\\S]*(For the bar only|Never set UNIT_ALL))[\\s\\S]*- `\\./saytw test`", why: "a target with no UNIT_ALL gets one list, no warning, no bar"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "./saytw test", env: {}}, {cmd: "UNIT_ALL=1 ./saytw test", env: {}}]], matches: "run these[^\\n]*\\n- `\\./saytw test`\\n\\nIn a fresh actor", why: "the same plain step twice is listed once"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "(cd a && ./saytw generate)", env: {}}, {cmd: "s=$(git status --porcelain --untracked-files=all -- :/) || exit 1; if [ -n \"$s\" ]; then exit 1; fi", env: {}}, {cmd: "(cd a && UNIT_ALL=1 ./saytw test)", env: {}}]], matches: "run these[^\\n]*\\n- `\\(cd a && \\./saytw generate\\)`\\n- `\\(cd a && \\./saytw test\\)`\\n\\nIn a fresh actor[\\s\\S]*For the bar only[\\s\\S]*git status --porcelain", why: "the no-diff step fails before a commit: not in Claude's list, still in the bar"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "./saytw lint", env: {}}, {cmd: "./saytw test", env: {}}]], matches: "^(?![\\s\\S]*git add)[\\s\\S]*$", why: "no generate step, no git add line"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "./saytw test", env: {}}]], matches: "first plain test runs every suite[\\s\\S]*PRONTO-3630", why: "the first plain test in a fresh actor is said to run every suite"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}], matches: "plain `\\./saytw test`[\\s\\S]*Never set UNIT_ALL or pass --all[\\s\\S]*offline", why: "the fallback says the same"},
	]}
	"factory run: buildBrief keeps a verify-only step out of Actor 1's run list and says how it may check one scenario (PRONTO-3814)": {suite: "factory", steps: [
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [
			{cmd: "(cd apps/brawl-chess && ./saytw generate)", env: {}},
			{cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", env: {}},
			{cmd: "(cd apps/brawl-chess && INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host)", env: {}, verifyOnly: true},
		]], matches: "run these[^\\n]*\\n- `\\(cd apps/brawl-chess && \\./saytw generate\\)`\\n- `\\(cd apps/brawl-chess && \\./saytw test\\)`\\n\\n", why: "the run list holds the target's own verbs, the plain test, and stops"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [
			{cmd: "(cd apps/brawl-chess && ./saytw generate)", env: {}},
			{cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", env: {}},
			{cmd: "(cd apps/brawl-chess && INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host)", env: {}, verifyOnly: true},
		]], matches: "For the bar only[^\\n]*\\n- `\\(cd apps/brawl-chess && \\./saytw generate\\)`\\n- `\\(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test\\)`\\n- `\\(cd apps/brawl-chess && INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 \\./saytw integrate@host\\)`", why: "the bar keeps the verify verb, the full test"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [
			{cmd: "(cd apps/brawl-chess && ./saytw generate)", env: {}},
			{cmd: "(cd apps/brawl-chess && UNIT_ALL=1 ./saytw test)", env: {}},
			{cmd: "(cd apps/brawl-chess && INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host)", env: {}, verifyOnly: true},
		]], matches: "check one scenario you changed, run `ONLY=<scenario id> MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip \\./saytw integrate@host`", why: "one scenario of its own, never the suite"},
		{call: "factoryjob.buildBrief", args: [{key: "PP-12", title: "t"}, "", [{cmd: "./saytw test", env: {}}]], matches: "^(?![\\s\\S]*ONLY=<scenario id>)[\\s\\S]*$", why: "a target with no verify verb is not told about scenarios"},
	]}
}
