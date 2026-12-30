package scenarios

// The app's own native code on an emulator (android/test/bridge/run.sh): a stand-in for a vendor's camera library
// opens the emulator's camera. Each scenario starts with no permission given.
let allow = {native: {id: "com.android.permissioncontroller:id/permission_allow_foreground_only_button", tap: true}, why: "Android's own dialog"}
let refuse = {native: {id: "com.android.permissioncontroller:id/permission_deny_button", tap: true}, why: "Android's own dialog"}
let refuseAgain = {native: {id: "com.android.permissioncontroller:id/permission_deny_and_dont_ask_again_button", tap: true}, why: "Android's own dialog, the second time"}

scenarios: {
	"allowed, the camera takes a picture and the page has its answer": {steps: [
		{open: "/"},
		{click: "#open"}, allow,
		{native: {text: "Take"}, timeout: 20},
		{pause: 2, why: "the camera starts"},
		{native: {text: "Take", tap: true}},
		{text: {of: "#answer", matches: "^finished demo [1-9][0-9]*x[1-9][0-9]*$"}, timeout: 20},
		{text: {of: "#said", is: "shown"}},
		{log: "PRONTO BRIDGE camera answered"},
		{shot: "taken"},
		{click: "#open"},
		{native: {text: "Take"}, timeout: 20},
		{shot: "open"},
		{press: "Escape", why: "the person closes the camera midway"},
		{text: {of: "#answer", is: "abandoned"}},
		{log: {absent: "demo"}, why: "a message may carry a session's token"},
	]}

	"refused twice, the page may send the person to the settings": {steps: [
		{open: "/"},
		{click: "#open"}, refuse,
		{text: {of: "#answer", is: "BridgeDenied"}},
		{click: "#open"}, refuseAgain,
		{text: {of: "#answer", is: "BridgeDenied for good"}},
		{click: "#settings"},
		{native: {text: "App info"}, timeout: 20},
	]}

	"past its own time, or left by the page, it is taken down": {steps: [
		{open: "/"},
		{click: "#brief"}, allow,
		{text: {of: "#answer", is: "BridgeError"}, timeout: 20},
		{log: "TimeoutCancellationException"},
		{click: "#leave"},
		{native: {text: "Take"}, timeout: 20},
		{text: {of: "#answer", is: "AbortError"}, timeout: 20},
		{click: "#other"},
		{text: {of: "#answer", is: "BridgeUndeclared"}, why: "the tap reached the page, so nothing covers it"},
	]}
}
