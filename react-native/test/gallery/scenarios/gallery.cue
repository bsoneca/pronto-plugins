package scenarios

// The Android scenario runner and its driver over the React Native screen (gallery.sh).
scenarios: {
	"a form is filled, cleared by the page and filled again": {
		steps: [
			{open: "/"},
			{fill: {in: "#name", value: "ada"}},
			{text: {of: "#log", is: "name=ada"}},
			{fill: {in: "#name", value: "grace"}},
			{value: {of: "#name", is: "grace"}},
			{click: "#clear"},
			{value: {of: "#name", is: ""}},
			{fill: {in: "#name", value: "a"}},
			{value: {of: "#name", is: "a"}, why: "the field kept nothing of what the page cleared"},
		]
	}
	"a page asks for the whole screen": {
		steps: [{open: "/"}, {click: "#full"}, {text: {of: "#log", is: "full"}}, {fills: {of: "#dock"}}]
	}
}
