package expo

import (
	"encoding/json"
	"strings"
)

_t: (#Host & {app: "sample-app"}).files
_say: json.Unmarshal(_t[".say.json"].text).say
platforms: [for verb in ["setup", "build", "test", "launch"] {_say[verb].rulemap.expo.platform}] & ["expo", "expo", "expo", "expo"]
generateFirst: [for verb in ["build", "test", "launch"] {_say[verb].rulemap.expo.cmds[0].do}] & ["bayt-task generate", "bayt-task generate", "bayt-task generate"]
applicationId: json.Unmarshal(_t["expo/app.json"].text).expo.android.package & "dev.pronto.expo.sample_app"
route:         strings.Contains(_t["expo/index.js"].text, "asset://sample-app/") & true
standalone: [for path, _ in _t if strings.HasPrefix(path, "android/") || strings.HasSuffix(path, "/MainActivity.kt") {path}] & []
