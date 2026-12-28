# Local infrastructure

The [Colima configuration](../../infrastructure/local/colima.yaml) describes
the Docker host for the [K3d cluster](kubernetes-cluster.md). For setup, operation
and recovery, use the [Colima runbook](../runbooks/colima.md).

```text
macOS on Apple M3 (ARM64, 16 GB RAM)
  Docker CLI --context colima-project2027
    └── Docker socket discovered from Colima
          └── Colima VM project2027 (Linux ARM64, Apple Virtualization)
                └── Docker Engine
                      └── k3d-managed K3s nodes
```

Colima manages the VM and Docker daemon. The Docker context selects the
daemon for each command. K3d uses that daemon to create and remove
K3s nodes as containers. See [ADR 0001](../decisions/0001-local-platform.md)
for alternatives and trade-offs.

The [setup guide](../runbooks/infrastructure-setup.md#2-identify-the-owner)
includes an ownership check because an earlier cluster ran on profile
`default` with the same cluster name.

## Configuration decisions

| Setting | Effect and reason |
| --- | --- |
| `cpu: 4` | Four virtual CPUs give Docker and the nodes room to run concurrently while sharing the M3 with macOS. |
| `memory: 8` | The VM gets 8 GiB, about half the host memory. Linux, Docker and all three nodes share this budget. Concurrent VMs also consume host memory. |
| `disk: 100` | The runtime disk can hold up to 100 GiB of images, layers and volumes. Colima 0.10.3 has a separate root disk, 20 GiB by default. Both consume host storage. |
| `arch: aarch64` | Match Apple Silicon with a native ARM64 Linux guest. Prefer images that publish `linux/arm64` builds. |
| `vmType: vz` | Use Apple's Virtualization framework on this Mac. The lab requires no nested hypervisor. |
| `mountType: virtiofs` | Use the file-sharing driver supported by VZ. This selects a driver and leaves mount paths at Colima defaults. Shared paths expose host files to the guest. |
| `runtime: docker` | Expose Docker Engine and its API to the host CLI and k3d. |
| `autoActivate: false` | Create the lab context without switching the Docker CLI away from the current daemon. |
| `kubernetes.enabled: false` | Keep Colima's built-in K3s off so k3d will be the sole cluster manager. |

The profile name comes from the directory and `--profile` flag. Colima
0.10.3 fixes architecture, VM type, mount type and runtime at creation.
The data disk can grow but cannot shrink in place. Changes in Git do not
automatically update the local copy.

## References

The profile targets Colima 0.10.3. Its settings follow the
[configuration guide](https://colima.run/docs/configuration/),
[profile guide](https://colima.run/docs/profiles/),
[versioned YAML template](https://github.com/abiosoft/colima/blob/v0.10.3/embedded/defaults/colima.yaml)
and [startup handling](https://github.com/abiosoft/colima/blob/v0.10.3/cmd/start.go).
