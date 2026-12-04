// The incident and fingerprint machines (devflow/workflow_alerts.cue) hold the lines they quote: every quote
// is in the file it names, word for word. The states each machine derives are held to cases in
// devflow/workflow_alerts_cases.cue (`cue vet -c=false ./devflow`). A quote from `pronto:AGENTS.md` is
// another repository's, which quotesMissing does not read.
package unit

import (
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_alertQuotes: [
	for _, st in df.workflow.alerts.incident.states if st.src.quote != _|_ {st.src},
	for r in df.workflow.alerts.incident.forbid if r.src.quote != _|_ {r.src},
	for _, st in df.workflow.alerts.fingerprint.states if st.src.quote != _|_ {st.src},
	for r in df.workflow.alerts.fingerprint.forbid if r.src.quote != _|_ {r.src},
]

cases: {
	"devflow alerts workflow: every quote is in the file it names, word for word": {suite: "devflow", steps: [
		{call: "queue.quotesMissing", args: [[for s in _alertQuotes {file: s.file, quote: s.quote}]], expect: []},
	]}
	"devflow alerts workflow: a quote the file does not hold is reported missing": {suite: "devflow", steps: [
		{call: "queue.quotesMissing", args: [[{file: "alerts/README.md", quote: "a line this file never held"}]], expect: [{file: "alerts/README.md", quote: "a line this file never held"}]},
	]}
}
