// What the node's Dapr control plane runs, read from a live install of the chart dapr.nu vendors (kubectl get -o json; the uids,
// resource versions, times, status and service addresses taken out), so tests/unit/dapr.cue holds the rendering to it: the
// scheduler's StatefulSet and Services, and the pod templates of the operator, sentry and the injector, which a change of size
// must leave as they are (a template that differs restarts the one pod left).
@extern(embed)

package fixtures

live: {
	schedulerStatefulSet: _ @embed(file="live-scheduler-statefulset.json")
	schedulerService:     _ @embed(file="live-scheduler-service.json")
	schedulerServiceA:    _ @embed(file="live-scheduler-service-a.json")
	operatorTemplate:     _ @embed(file="live-operator-template.json")
	sentryTemplate:       _ @embed(file="live-sentry-template.json")
	injectorTemplate:     _ @embed(file="live-injector-template.json")
}
