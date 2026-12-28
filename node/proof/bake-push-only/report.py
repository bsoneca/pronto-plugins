#!/usr/bin/env python3
"""Reads what one phase of run.sh left, and compares the phases.

    report.py snapshot --registry URL --services web,api --tag TAG --phase NAME --meta FILE --counts FILE --local yes|no --out FILE
    report.py compare FILE...      (the phases' snapshots, in order: before-1 before-2 after-cold after-warm)

A snapshot holds, for each service: the digest bake's metadata file names (what the engine reads), the digest the registry serves for the
tag, the image's config and layer digests, and the compressed size (the manifest's config and layers). It also holds the bytes the client
received, the repositories the registry holds, and whether the image was loaded into the local docker.
"""
import json, sys, urllib.request, urllib.error

ACCEPT = ", ".join([
    "application/vnd.oci.image.index.v1+json", "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json", "application/vnd.docker.distribution.manifest.v2+json",
])


def get(url):
    req = urllib.request.Request(url, headers={"Accept": ACCEPT})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read(), r.headers.get("Docker-Content-Digest")


def image(registry, repo, ref):
    body, digest = get(f"{registry}/v2/{repo}/manifests/{ref}")
    m = json.loads(body)
    if "manifests" in m:  # an index: the first image it names, and the index's own digest
        child, _ = get(f"{registry}/v2/{repo}/manifests/{m['manifests'][0]['digest']}")
        m = json.loads(child)
    layers = [(l["digest"], l["size"]) for l in m["layers"]]
    return {
        "manifest": digest,
        "config": m["config"]["digest"],
        "layers": [d for d, _ in layers],
        "compressed_bytes": m["config"]["size"] + sum(s for _, s in layers),
    }


def snapshot(a):
    meta = json.load(open(a["--meta"]))
    counts = json.load(open(a["--counts"]))
    services = {}
    for svc in a["--services"].split(","):
        got = image(a["--registry"], f"probe-{svc}", a["--tag"])
        got["metadata"] = meta[svc]["containerimage.digest"]
        services[svc] = got
    catalog = json.loads(get(f"{a['--registry']}/v2/_catalog")[0])["repositories"]
    out = {"phase": a["--phase"], "services": services, "repositories": sorted(catalog),
           "to_client": counts["to_client"], "to_server": counts["to_server"], "loaded_locally": a["--local"] == "yes"}
    json.dump(out, open(a["--out"], "w"), indent=1)


def mb(n):
    return f"{n / 1e6:9.2f} MB"


def compare(files):
    ph = {p["phase"]: p for p in (json.load(open(f)) for f in files)}
    b1, b2, ac, aw = (ph[k] for k in ("before-1", "before-2", "after-cold", "after-warm"))
    services = sorted(b1["services"])
    failures, inconclusive = [], []

    print("\nbytes the client received from the buildkitd (the tunnel's direction that carries the image tar)")
    for p in (b1, b2, ac, aw):
        print(f"  {p['phase']:<11} {mb(p['to_client'])}   sent {mb(p['to_server'])}   loaded into the local docker: {'yes' if p['loaded_locally'] else 'no'}")
    size = sum(b1["services"][s]["compressed_bytes"] for s in services)
    print(f"  the two images' compressed sizes (manifest config + layers): {mb(size)}")
    saved = {p["phase"]: b1["to_client"] - p["to_client"] for p in (ac, aw)}
    for name, n in saved.items():
        print(f"  received before minus received after ({name}): {mb(n)}")

    print("\ndigests")
    print(f"  {'service':<8}{'phase':<12}{'bake metadata (what the engine reads)':<72}{'registry serves'}")
    for s in services:
        for p in (b1, b2, ac, aw):
            x = p["services"][s]
            print(f"  {s:<8}{p['phase']:<12}{x['metadata']:<72}{x['manifest']}")

    for s in services:
        for p in (b1, b2, ac, aw):
            x = p["services"][s]
            if x["metadata"] != x["manifest"]:
                failures.append(f"{p['phase']}/{s}: bake's metadata names {x['metadata']}, the registry serves {x['manifest']}")
        if b1["services"][s] != {**b2["services"][s]}:
            inconclusive.append(f"{s}: two builds with the default outputs differ ({b1['services'][s]['manifest']} and {b2['services'][s]['manifest']}), so this build is not reproducible here and a difference proves nothing")
        for p in (ac, aw):
            for k in ("manifest", "metadata", "config", "layers"):
                if b1["services"][s][k] != p["services"][s][k]:
                    failures.append(f"{p['phase']}/{s}: {k} differs from before-1: {b1['services'][s][k]} -> {p['services'][s][k]}")
    if inconclusive:
        print("\nINCONCLUSIVE:\n  " + "\n  ".join(inconclusive))
        return 2

    for name, n in saved.items():
        if n < 0.8 * size:
            failures.append(f"{name}: the client received {mb(n).strip()} less than in before-1; the tar should account for about the images' compressed size ({mb(size).strip()})")
    if any(p["loaded_locally"] for p in (ac, aw)):
        failures.append("an image was loaded into the local docker after the change")
    if not (b1["loaded_locally"] and b2["loaded_locally"]):
        failures.append("the control did not load the images into the local docker: the default output is not what this proof assumes")
    want = sorted(f"probe-{s}" for s in services)
    for p in (ac, aw):
        if p["repositories"] != want:
            failures.append(f"{p['phase']}: the registry holds {p['repositories']}, wanted only {want} (a dependency target was pushed)")

    print()
    if failures:
        print("FAIL:\n  " + "\n  ".join(failures))
        return 1
    print("PASS: the digests (bake's metadata, the registry's manifest, config and layers) are equal with one output and with two, "
          "the image tar no longer reaches the client, nothing is loaded locally, and only the services are pushed.")
    return 0


if __name__ == "__main__":
    if sys.argv[1] == "snapshot":
        args = dict(zip(sys.argv[2::2], sys.argv[3::2]))
        snapshot(args)
    elif sys.argv[1] == "compare":
        sys.exit(compare(sys.argv[2:]))
    else:
        sys.exit("usage: report.py snapshot|compare ...")
