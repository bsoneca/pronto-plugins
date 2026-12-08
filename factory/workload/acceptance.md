# Acceptance

- [ ] A new run is admitted only when the unified config, host memory, and two Ready worker nodes pass checks. {#accept-admit}
- [ ] Implementation runs on worker node A with credential injection while verification runs on worker node B without credential injection. {#accept-placement}
- [ ] Bundles crossing from actor A to actor B reject `.github/` changes and secret patterns before verification. {#accept-sanitize}
- [ ] Actor B confirms non-root uid 1000, gVisor kernel, placeholder token, MITM TLS verification, and fail-closed blocked targets. {#accept-isolation}
