#!/usr/bin/env python3
"""A node's answer to `kubectl -n <ns> get deployments -o json` (argv[1]: the command line), as the mirror stand-ins give it:
the flagd Deployment of the release serving <ns>, which mounts the ConfigMap <ns>-flags at /etc/flags-live and reads flags.json
from it. FAKE_NO_MOUNT set: the Deployment of a release that was never served, with no such volume."""
import json, os, re, sys

ns = re.search(r" -n ([a-z0-9-]+) ", sys.argv[1]).group(1)
sources = json.dumps([{"uri": "/etc/flags-live/flags.json", "provider": "file"}])
container = {"name": "flagd", "env": [{"name": "FLAGD_SOURCES", "value": sources}]}
pod = {"containers": [container]}
if not os.environ.get("FAKE_NO_MOUNT"):
    container["volumeMounts"] = [{"name": "files", "mountPath": "/etc/flags-live", "readOnly": True}]
    pod["volumes"] = [{"name": "files", "configMap": {"name": f"{ns}-flags"}}]
print(json.dumps({"items": [{"metadata": {"name": f"{ns}-flagd"}, "spec": {"template": {"spec": pod}}}]}))
