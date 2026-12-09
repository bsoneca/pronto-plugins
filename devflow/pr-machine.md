# The PR machine

<!-- Generated from pronto-plugins devflow/workflow_pr.json by `pronto-devflow workflow --diagram` (deno run -A devflow/workflow_cli.ts --diagram > devflow/pr-machine.md). Not edited by hand. -->

A pull request is in the first state, top to bottom, whose guard holds on the facts read for its head; each node is coloured by the state's default actor (a step's own actor, in brackets, takes over when it holds).

```mermaid
flowchart TD
  start(["facts of the head"])
  start --> d0{"merged=true"}
  d0 -- yes --> s0
  s0["merged<br/>none"]:::none
  d0 -- no --> d1{"merged=false, open=false"}
  d1 -- yes --> s1
  s1["closed<br/>none"]:::none
  d1 -- no --> d2{"draft=true"}
  d2 -- yes --> s2
  s2["draft<br/>agent"]:::agent
  n2["pre-review<br/>ready"]:::note
  s2 -.- n2
  d2 -- no --> d3{"noAutomerge=true"}
  d3 -- yes --> s3
  s3["labelled<br/>agent"]:::agent
  n3["disarm<br/>lead-merge (lead)<br/>wait-ci (lead)<br/>fix-ci<br/>merge-main<br/>retarget<br/>remove-label<br/>wait"]:::note
  s3 -.- n3
  d3 -- no --> d4{"baseMain=false"}
  d4 -- yes --> s4
  s4["stacked<br/>agent"]:::agent
  n4["hold-it<br/>wait-base<br/>retarget<br/>new-head"]:::note
  s4 -.- n4
  d4 -- no --> d5{"conflict=true"}
  d5 -- yes --> s5
  s5["conflict<br/>agent"]:::agent
  n5["merge-main<br/>regenerate"]:::note
  s5 -.- n5
  d5 -- no --> d6{"ci=none, gate!=failure #124; ci=pending, gate!=failure #124; gate=none #124; gate=pending"}
  d6 -- yes --> s6
  s6["checking<br/>automerge"]:::automerge
  n6["wait"]:::note
  s6 -.- n6
  d6 -- no --> d7{"codexSecurity=block, githubTouched=true #124; codexPractices=block, githubTouched=true"}
  d7 -- yes --> s7
  s7["codex-strict<br/>agent"]:::agent
  n7["split-github<br/>push-fix<br/>file-p2"]:::note
  s7 -.- n7
  d7 -- no --> d8{"codexSecurity=block, round#gt;=3 #124; codexPractices=block, round#gt;=3"}
  d8 -- yes --> s8
  s8["codex-triage<br/>agent"]:::agent
  n8["push-fix<br/>link-followup"]:::note
  s8 -.- n8
  d8 -- no --> d9{"codexSecurity=block #124; codexPractices=block"}
  d9 -- yes --> s9
  s9["codex-fix<br/>agent"]:::agent
  n9["push-fix<br/>file-p2"]:::note
  s9 -.- n9
  d9 -- no --> d10{"gate=failure #124; ci=failure #124; redOther=true"}
  d10 -- yes --> s10
  s10["red<br/>agent"]:::agent
  n10["push-fix<br/>allowlist-with-reason"]:::note
  s10 -.- n10
  d10 -- no --> d11{"held=true"}
  d11 -- yes --> s11
  s11["held<br/>owner"]:::owner
  n11["admin-merge (agent)<br/>admin-merge-yes (agent)<br/>review-first (agent)<br/>ask-owner (owner)"]:::note
  s11 -.- n11
  d11 -- no --> d12{"ci=success, gate=success, greenMin#gt;=61"}
  d12 -- yes --> s12
  s12["automerge-stuck<br/>agent"]:::agent
  n12["fix-automerge<br/>close-with-reason"]:::note
  s12 -.- n12
  d12 -- no --> s13
  s13["green<br/>automerge"]:::automerge
  n13["wait"]:::note
  s13 -.- n13
  steps["any open state: retitle, run-scenarios, add-cases"]:::note
  before["before merge, report only:<br/>opus-review<br/>pre-review<br/>p2-unfiled<br/>auto-merge-unarmed<br/>armed-off-main<br/>round-warn"]:::note
  classDef none fill:#f3f4f6,stroke:#6b7280,color:#111
  classDef agent fill:#dbeafe,stroke:#1d4ed8,color:#111
  classDef automerge fill:#dcfce7,stroke:#15803d,color:#111
  classDef owner fill:#fee2e2,stroke:#b91c1c,color:#111
  classDef note fill:#fff,stroke:#9ca3af,color:#374151,font-size:12px
```
