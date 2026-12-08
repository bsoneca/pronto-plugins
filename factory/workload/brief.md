---
pronto: alpha
name: factory-workload
business: internal engineering factory control plane
stage: prototype
team: squad
cluster: ate
terminal: omnishell
loop: sayt
build: bayt
---

# Factory Workload

An internal engineering tool that tracks sandboxed factory runs across two isolated worker nodes.

## Data

A run ledger holding each issue run, the two sandbox actors assigned to implement and verify it, and the isolation checks recorded for the verification actor.

## Screens

- **Queue** — list active and completed factory runs with their budget cap, placement, and outcome.
- **Run detail** — inspect one run's implement actor, verify actor, gate checks, and isolation probe results.

## Behavior

Every run starts on a verified budget cap, executes implementation in an actor with injected model credentials, strips credentials before transferring commits, and verifies gates and isolation on a separate worker node.

![[acceptance]]

## Out of scope

Direct host execution, shared Mac mounts, and releasing to production.
