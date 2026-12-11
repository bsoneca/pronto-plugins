// The host files of a pronto node (README.md, "The node host"): the Docker cleanup, as the files a
// repository that holds a node's values vendors, byte for byte and with no header, by
// `bin/pronto-node --host <dir>`. Its harness.sh compares them with this repository's at a pin.
@extern(embed)

package host

_dockerGC:   _ @embed(file="docker-gc.sh", type=text)
_daprHeal:   _ @embed(file="dapr-heal.sh", type=text)
_diskWatch:  _ @embed(file="disk-watch.sh", type=text)
_hostNu:     _ @embed(file="host.nu", type=text)
_kubelet:    _ @embed(file="kubelet.nu", type=text)
_registries: _ @embed(file="registries.nu", type=text)
_k3sApply:   _ @embed(file="k3s-apply.nu", type=text)
_schema:     _ @embed(file="schema/host.cue", type=text)
_dapr:       _ @embed(file="dapr.nu", type=text)
_daprRender: _ @embed(file="dapr/dapr.cue", type=text)
_daprChart:  _ @embed(file="dapr/1.16.21.cue", type=text)

// The files, from the root of the directory they are written into.
#Files: {
	"node-host/docker-gc.sh":    _dockerGC
	"node-host/dapr-heal.sh":    _daprHeal
	"node-host/disk-watch.sh":   _diskWatch
	"node-host/host.nu":         _hostNu
	"node-host/kubelet.nu":      _kubelet
	"node-host/registries.nu":   _registries
	"node-host/k3s-apply.nu":    _k3sApply
	"node-host/schema/host.cue": _schema
	// The Dapr control plane's staged command and what it renders (dapr-vendor.nu, which writes the chart, runs on a dev machine only).
	"node-host/dapr.nu":          _dapr
	"node-host/dapr/dapr.cue":    _daprRender
	"node-host/dapr/1.16.21.cue": _daprChart
}

#Host: {
	files: {
		for path, body in #Files {(path): {seed: false, text: body}}
	}
}
