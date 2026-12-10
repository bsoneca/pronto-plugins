// The broker's GitHub sign-in: the person read from GitHub's API under their numeric id, with the primary address only when GitHub
// verified it. GitHub here is a stand-in (github.js).
package unit

cases: {
	"a GitHub sign-in gives the tenant a subject from the numeric id and the primary verified address": {suite: "identity", steps: [
		{call: "gh.brokered", expect: {asked: "user:email", byNumericId: true, name: null, email: "octo@example.test"}},
	]}
	"GitHub's unverified primary address, and its public one, never reach a tenant": {suite: "identity", steps: [
		{call: "gh.brokered", args: [{verified: false}], holds: {email: null}},
	]}
	"a tenant that asks for no address is asked no scope and learns none": {suite: "identity", steps: [
		{call: "gh.brokered", args: [{scope: "openid"}], expect: {asked: "", byNumericId: true, name: null, email: null}},
	]}
	"a code GitHub refuses in a 200 signs no one in": {suite: "identity", steps: [
		{call: "gh.brokered", args: [{code: "other"}], holds: {refused: "access_denied"}},
	]}
}
