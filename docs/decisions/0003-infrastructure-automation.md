# ADR 0003 — Use Make and Bash for local infrastructure

Accepted on 2026-12-28 for the single-Mac lab.

## Context

Colima owns the VM and Docker socket. K3d owns the cluster containers and
network. Each tool already consumes a repository YAML file. The operator
needs to inspect those tools, sequence startup and shutdown, repair access
and detect failures without replacing an existing cluster. The same cluster
name and API port have previously referred to nodes on a different engine.

## Decision

Use GNU Make 3.81 as the command interface and macOS Bash 3.2 for the
[operational steps](../runbooks/infrastructure-automation.md). Keep targets
phony so a file named `status` cannot suppress a check. Read the native
configuration with Ruby's YAML parser and jq. Get current state from the
owning CLIs on each invocation. Require matching profile, socket, engine
and API publication before Kubernetes access.

Startup can initialise absent resources and resume stopped ones. Report
drift for review. Keep deletion separate, with a named data-loss prompt.
Use isolated K3d client files and merge access explicitly. Test state
transitions with simulated commands and exercise read-only checks on the
development Mac.

## Alternatives

- **Manual commands** remain useful for learning and diagnosis. Repeating
  the endpoint selection and context repair by hand increases the risk of
  targeting another engine.
- **Terraform** offers plans, dependencies and durable state for managed
  infrastructure. Wrapping the same local CLI actions in provisioners
  would still require scripts for socket discovery, readiness, credential
  handling and safe shutdown. It would add state ownership and recovery
  work for a VM and cluster that already have native lifecycle tools.
  Revisit Terraform for AWS networking, IAM and EKS in a separate phase.

## Consequences

A new engineer can trace each target to the commands in the manual
runbooks. The local workflow needs no separate state backend. It also
provides no continuous reconciliation, cross-process lock, full drift
plan or data migration. Run one operator session at a time. Recheck CLI
JSON output and flags on upgrades. Mock tests cannot prove real startup,
port forwarding or restore behaviour. Verify those separately in an
authorised disposable environment.
