# Colima runbook

Use the [setup guide](infrastructure-setup.md) for prerequisites and
[engine inventory](infrastructure-setup.md#2-identify-the-owner). Make
handles normal [VM startup and shutdown](infrastructure-automation.md#target-reference).
The manual procedure below explains what happens at the VM layer. Work
from the checkout root in the same macOS zsh session. Leave other profiles
alone. See [architecture](../architecture/local-infrastructure.md) for the
resource choices and immutability constraints.

## Inspect profiles and contexts

```sh
base="${COLIMA_HOME:-$HOME/.colima}"
profile_file="$base/project2027/colima.yaml"
previous_context="$(docker context show)"
printf 'Profile file %s\nSelected Docker context %s\n' "$profile_file" "$previous_context"
colima list
docker context ls
```

The variables record the actual configuration path and previous selection.
Compare the two inventories. If a matching directory, profile or context
already exists, confirm ownership. Do not overwrite a partial profile.

## Apply the configuration once

Only for a missing profile and directory, create a private directory and
copy the [reviewed YAML](../../infrastructure/local/colima.yaml). The second
`mkdir` fails on an existing directory. `cp -n` refuses replacement.
`cmp` should exit silently. This does not start the VM.

```sh
(
  set -eu
  umask 077
  mkdir -p "$base"
  mkdir "$base/project2027"
  cp -n infrastructure/local/colima.yaml "$profile_file"
  cmp infrastructure/local/colima.yaml "$profile_file"
)
```

## Configuration drift

Run `make preflight` to compare repository-managed settings with the profile.
For local inspection, `diff -u infrastructure/local/colima.yaml "$profile_file"`
shows every difference, including comments and defaults added by Colima.
Exit 1 means differences. Keep local configuration private. For a running
VM, compare the [live resources](#connect-to-the-vm-and-check-resources).

If a managed value differs, review the desired change first. For a local
correction, back up data and obtain downtime approval. Run `make down` and
verify `project2027` is stopped with `colima list`. Protect the old file
before editing. The following sequence opens the editor only after a
successful copy and reports its backup path.

```sh
profile_backup=$(mktemp "$profile_file.backup.XXXXXXXX") &&
  cp "$profile_file" "$profile_backup" &&
  printf 'Backup saved at %s\n' "$profile_backup" &&
  vi "$profile_file"
```

Edit only approved settings. Recheck the diff and `make preflight`, then
`make infra-up` and `make cluster-start` for a retained cluster. Verify
with `make status`. For rollback with the VM stopped and no intervening
edits, `cp "$profile_backup" "$profile_file"` restores the saved file.
Recheck drift. Stop for a separate migration plan if an immutable option
or disk reduction prevents an in-place change.

## Start the lab

Skip if running. For an exact copy, the comparison gates manual startup.
The explicit flags preserve the Docker selection and local settings.
Expect successful startup of `project2027`. For expanded defaults, use
`make infra-up` after the managed settings pass review.

```sh
cmp infrastructure/local/colima.yaml "$profile_file" &&
  colima start --profile project2027 --activate=false --save-config=false
```

## Check status

| Command | Purpose | Expected result after startup |
| --- | --- | --- |
| `colima list` | Verify the running VM and its configured resources. | `project2027` shows `Running`, `aarch64`, 4 CPUs, 8 GiB memory, 100 GiB disk and Docker. |
| `colima status --profile project2027 --extended` | Inspect the named VM and runtime. | A running profile with Docker, VZ and VirtioFS details. A stopped profile may return a nonzero status. |

## Verify Docker connectivity

Check context selection and the lab endpoint before contacting the daemon.

```sh
docker context show
colima status --profile project2027 --json | jq -er '.docker_socket'
docker context inspect colima-project2027 --format '{{.Endpoints.docker.Host}}'
```

The first command prints the active context. Expect the saved name because
automatic activation is disabled. The next commands print the actual socket
URIs reported by the running VM and Docker. They must agree. If either
is missing or points elsewhere, stop here. [Configure DOCKER_HOST for K3d](k3d.md#verify-the-engine)
from that verified endpoint when ready to manage a cluster.

| Command | Purpose | Expected result |
| --- | --- | --- |
| `docker --context colima-project2027 version` | Test the lab daemon directly. | Both client and server versions appear. Client output alone is insufficient. |
| `docker --context colima-project2027 info --format '{{.Name}} OS={{.OSType}} arch={{.Architecture}} CPUs={{.NCPU}}'` | Check the resources visible to Docker. | `colima-project2027` running Linux on ARM64 with four CPUs. |
| `docker --context colima-project2027 ps` | Verify the engine answers container queries without starting a container. | A table of running containers. Headers alone are normal for an empty lab. |
| `docker --context colima-project2027 system df` | Inspect Docker storage consumption. | Usage by images, containers, volumes and build cache. |

## Connect to the VM and check resources

From macOS, open a shell on the lab VM. Expect a Linux shell prompt.

```sh
colima ssh --profile project2027
```

Run these commands **in the VM**, in order.

| Command | Purpose | Expected result |
| --- | --- | --- |
| `nproc` | Count available virtual CPUs. | `4`. |
| `free -h` | Inspect guest memory. | The `Mem:` total is close to 8 GiB. Kernel reservations reduce the visible total. |
| `uname -m` | Check guest architecture. | `aarch64`. |
| `df -h` | Inspect mounted filesystems and free space. | Filesystem sizes and usage. The root filesystem is separate from the 100 GiB runtime disk. Usable capacity may be lower than configured. |
| `exit` | Close the remote shell. | You return to the macOS prompt. The VM stays running. |

## Stop the lab

With approval, [stop K3d first](k3d.md#stop-and-restart). Verify
`docker --context colima-project2027 ps` has no running containers.
If anything remains, investigate before shutting down.

```sh
colima stop --profile project2027
colima list
docker context show
```

Expect the dedicated VM to stop with data retained and the original
Docker selection unchanged.

## Return to the previous environment

### Restore the original Docker context

If the recorded context is still active, no switch is needed. Otherwise,
restore any previous `DOCKER_HOST` and `DOCKER_CONTEXT` environment settings
first. Use the following only if the saved context still exists.

```sh
docker context use "${previous_context:?Use the context recorded before startup}"
docker context show
docker version
```

The first command selects the saved context and refuses an empty name.
The second confirms that name. The third should show both client and server
versions if the original daemon is running. If the original environment was
Docker Desktop with Colima's `default` VM stopped, leave that VM stopped.

### Switch to the default Colima profile

Use this path only when you want the existing **Colima** VM. Check
`colima list` for a profile called `default`. If absent, stop here to avoid
creating it. If already running, skip the start command.

```sh
colima start --profile default --activate=false --save-config=false
```

This starts the existing default VM without changing the active Docker
context or rewriting its configuration. Expect startup to complete successfully.

| Command | Purpose | Expected result |
| --- | --- | --- |
| `colima status --profile default` | Verify that VM is ready. | The default profile reports a running Docker runtime. |
| `docker context inspect colima --format '{{.Endpoints.docker.Host}}'` | Check where the default Colima context connects. | A Unix socket under the expected Colima home for the default profile. |
| `docker --context colima version` | Test that engine without changing the selected context. | Both client and server respond. |
| `docker context use colima` | Optional. Make this engine the persistent target for ordinary Docker commands. | Docker confirms the change to `colima`. |
| `docker context show` | Verify the optional switch. | `colima` if selected and no environment override takes precedence. |

## Troubleshooting

| Symptom | Likely cause and recovery | Confirm recovery |
| --- | --- | --- |
| Command missing or unknown flag | Check the host shell, PATH and installed versions against the [prerequisites](infrastructure-setup.md#1-install-tools-and-clone). | Both version commands succeed and the flags match the installed release. |
| Directory already exists or comparison fails | A profile already exists, the home path changed, or local edits differ. Check the printed home and review the diff. Preserve the existing files until the differences are understood. | The intended files match before the guarded start. |
| Startup fails during download or allocation | Check network access, free space and host memory pressure. Retry only after addressing the reported error. | The status checks show the lab running with the requested resources. |
| Docker reports a missing context or an unreachable socket | Confirm the VM is running, inspect the endpoint, and check for a different Colima home or Docker environment overrides. Avoid changing socket permissions. | The explicit lab version check returns both sections. |
| Docker works but expected containers are missing | Compare the active context with the lab endpoint. Docker Desktop may be answering. | The explicit lab container query returns the expected workload list. |
| SSH fails or resources differ | Verify the profile name, wait for startup to finish and compare the profile YAML. Check the runtime disk separately from the root filesystem. | Repeat the guest checks and compare them with the profile list. |
| The default context still targets Docker Desktop | Select the existing Colima profile using the default-profile procedure above. | The active context is `colima` and its server responds. |

If recovery would require replacing a profile or interrupting other workloads,
pause and review the impact first. See the official [Colima profile guide](https://colima.run/docs/profiles/)
and [Docker context guide](https://docs.docker.com/engine/manage-resources/contexts/).
